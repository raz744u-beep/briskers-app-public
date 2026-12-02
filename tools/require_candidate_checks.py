#!/usr/bin/env python3
"""Fail-closed, read-only GitHub CI gate for the isolated performance candidate.

Only the standard ephemeral GITHUB_TOKEN is used. No dependencies, dispatches,
reruns, credentials, signing material, or writes to GitHub are needed. A missing
run may arrive later, but only the newest run's current attempt can pass.
"""

import argparse
from dataclasses import dataclass
import json
import os
import re
import subprocess
import sys
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlencode
from urllib.request import HTTPRedirectHandler, Request, build_opener


CANDIDATE_BRANCH = "release/offline-first-stability-post-b2373-20261021"
CANDIDATE_BRANCHES = {CANDIDATE_BRANCH, "fix/post-b2382-ux-polish-20261021", "fix/b2423-first-open-local-cache-313", "fix/b2425-detail-firstpaint-regression-20261024", "fix/b2426-auto-stability-batch-20261025", "fix/b2428-findings-warranty-ui-20261025", "fix/b2436-jobs-redundant-offline-banner-20261026", "fix/b2443-job-detail-financial-status-stable-20261026", "fix/b2448-job-first-frame-compact-financial-20261026", "fix/b2448-jobs-list-first-paint-sql-priority-20261026", "fix/b2448-invoice-mileage-warranty-checkbox-20261026", "fix/b2448-job-detail-intake-departure-mileage-20261026", "fix/b2456-job-status-offline-first-frame-20261026", "fix/b2456-invoice-closed-list-immediate-20261026", "fix/b2464-local-financial-running-totals-20261026", "fix/b2467-invoices-local-first-cold-open-20261026", "fix/b2468-rolling-daily-local-totals-20261027", "fix/b2470-invoice-first-frame-refresh-race-20261027", "fix/b2471-new-invoice-customer-search-warranty-details-20261027", "fix/b2473-expense-editor-vehicle-required-fast-lines-20261027", "fix/b2476-job-mechanic-time-instant-local-20261027", "fix/b2478-crossmodule-local-first-regression-audit-20261027", "fix/b2480-paid-invoice-leaves-open-immediately-20261027", "fix/b2481-first-frame-loading-regression-20261027", "fix/b2487-dock-scroll-stability-20261028", "release/b2489-all-oct28-stable-fixes-20261028", "fix/b2489-appointment-date-selection-20261029", "release/bugs23-consolidated-20261029", "release/b2497-repair-history-searchbar-20261029", "release/gloria-sync-recovery-20261029", "release/focused-gloria-recovery-20261030", "release/oct30-vin-checksum-local-first-candidate", "fix/gloria-rounding-preflight-20261030", "fix/offline-recovery-proof-generic-20261031"}
PAYROLL_CANDIDATE = "candidate/payroll-enabled"
PAYROLL_VERIFICATION_BRANCH = "fix/tasks-test-parity-bugs30-20261106"
CANDIDATE_BRANCHES.add(PAYROLL_CANDIDATE)
# Owner-approved consolidated Bugs 33 phone test candidate. The gate still
# validates exact source, workflow identity and required successful checks.
BUGS33_RELEASE_BRANCH = "fix/bugs33-preserve-offline-financial-history-20261108"
BUGS38_SOURCE_BRANCH = "fix/bugs38-round1-historical-edit-guard"
BUGS38_CONSOLIDATED_BRANCH = "fix/bugs38-consolidated"
BACKUP_512_CANDIDATE_BRANCH = "candidate/backup-512-note9"
PAYROLL_REPAYMENT_BRANCH = "fix/payroll-unified-repayment-4775"
ESTIMATE_GROUPS_BRANCH = "candidate/estimate-groups-phone"
PAYROLL_DUPLICATE_DELETE_BRANCH = "fix/owner-payroll-duplicate-direct-delete"
OFFLINE_DELETE_TEST_BRANCH = "fix/owner-offline-pending-payment-delete"
LAN_WIFI_ANDROID_BRANCH = "candidate/lan-wifi-android"
CANDIDATE_BRANCHES.update({LAN_WIFI_ANDROID_BRANCH, BUGS33_RELEASE_BRANCH, BUGS38_CONSOLIDATED_BRANCH, BACKUP_512_CANDIDATE_BRANCH, PAYROLL_REPAYMENT_BRANCH, ESTIMATE_GROUPS_BRANCH, PAYROLL_DUPLICATE_DELETE_BRANCH, OFFLINE_DELETE_TEST_BRANCH})
BUILD_WORKFLOW = ".github/workflows/android-debug.yml"
REQUIRED_WORKFLOWS = {
    "diagnostics.yml": "Briskers Diagnostics",
    "ios-compile.yml": "Briskers iOS compile check",
}
GLORIA_RECOVERY_BRANCH = "fix/gloria-rounding-preflight-20261030"
GLORIA_RECOVERY_WORKFLOW = ("gloria-exact-total-regression.yml",
                            "Gloria exact-total recovery regression (draft)")


def workflows_for_branch(branch):
    workflows = dict(REQUIRED_WORKFLOWS)
    if branch in {PAYROLL_CANDIDATE, BUGS33_RELEASE_BRANCH, BUGS38_CONSOLIDATED_BRANCH, BACKUP_512_CANDIDATE_BRANCH, PAYROLL_REPAYMENT_BRANCH, ESTIMATE_GROUPS_BRANCH, PAYROLL_DUPLICATE_DELETE_BRANCH, OFFLINE_DELETE_TEST_BRANCH}:
        workflows["offline-recovery-android-check.yml"] = "Offline recovery Android debug verification"
        filename, name = GLORIA_RECOVERY_WORKFLOW
        workflows[filename] = name
    if branch in {BUGS33_RELEASE_BRANCH, BUGS38_CONSOLIDATED_BRANCH, BACKUP_512_CANDIDATE_BRANCH, PAYROLL_REPAYMENT_BRANCH, ESTIMATE_GROUPS_BRANCH, PAYROLL_DUPLICATE_DELETE_BRANCH, OFFLINE_DELETE_TEST_BRANCH}:
        workflows["retry-storm-regression.yml"] = "Retry storm protection"
        workflows["offline-recurring-component.yml"] = "Offline recurring component"
    if branch == GLORIA_RECOVERY_BRANCH:
        filename, name = GLORIA_RECOVERY_WORKFLOW
        workflows[filename] = name
    return workflows


ALLOWED_EVENTS = {"pull_request", "workflow_dispatch"}
PENDING_STATUSES = {"queued", "in_progress", "waiting", "pending", "requested"}
MAX_WAIT_SECONDS = 4500
REQUEST_TIMEOUT_SECONDS = 15


class GateError(RuntimeError):
    """A condition that must prevent Android build/signing."""


@dataclass(frozen=True)
class Context:
    repository: str
    repository_id: int
    branch: str
    sha: str
    verification_branch: str | None = None


def positive_integer(value, label):
    if type(value) is not int or value < 1:
        raise GateError(f"Missing or invalid {label}")
    return value


def context_from_environment(env, checkout_sha):
    repository = env.get("GITHUB_REPOSITORY", "")
    sha = env.get("GITHUB_SHA", "")
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository):
        raise GateError("Invalid GitHub repository")
    if not re.fullmatch(r"[0-9a-f]{40}", sha) or checkout_sha != sha:
        raise GateError("Checkout HEAD must equal the exact GITHUB_SHA")
    branch = env.get("GITHUB_REF", "").removeprefix("refs/heads/")
    if branch not in CANDIDATE_BRANCHES or env.get("GITHUB_REF") != f"refs/heads/{branch}":
        raise GateError("This gate is restricted to the isolated candidate branch")
    if env.get("GITHUB_EVENT_NAME") not in {"push", "workflow_dispatch"}:
        raise GateError("Unexpected Android workflow event")
    workflow_ref = f"{repository}/{BUILD_WORKFLOW}@refs/heads/{branch}"
    if env.get("GITHUB_WORKFLOW_REF") != workflow_ref:
        raise GateError("Unexpected Android workflow identity/ref")
    if env.get("GITHUB_WORKFLOW_SHA") != sha:
        raise GateError("Android workflow definition must be at GITHUB_SHA")
    try:
        repository_id = int(env.get("GITHUB_REPOSITORY_ID", ""))
    except ValueError as error:
        raise GateError("Invalid GitHub repository ID") from error
    positive_integer(repository_id, "repository ID")
    verification_branch = PAYROLL_VERIFICATION_BRANCH if branch == PAYROLL_CANDIDATE else None
    if branch == BUGS33_RELEASE_BRANCH and env.get("BRISKERS_BUGS38_RELEASE") == "true":
        verification_branch = BUGS38_SOURCE_BRANCH
    return Context(repository, repository_id, branch, sha, verification_branch)


class NoRedirects(HTTPRedirectHandler):
    # Never forward the ephemeral token to another location, even on redirects.
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise GateError("GitHub API redirected; refusing to continue")


class GitHubAPI:
    def __init__(self, token, *, api_url="https://api.github.com", deadline,
                 clock=time.monotonic):
        if api_url != "https://api.github.com" or not token:
            raise GateError("Expected GitHub.com API and ephemeral GITHUB_TOKEN")
        self.token = token
        self.api_url = api_url
        self.deadline = deadline
        self.clock = clock
        self.opener = build_opener(NoRedirects())

    def get(self, path, params=None):
        remaining = self.deadline - self.clock()
        if remaining <= 0:
            raise GateError("Timed out waiting for required checks")
        if not path.startswith("/repos/") or "?" in path or "#" in path:
            raise GateError("Invalid GitHub API path")
        url = self.api_url + path
        if params:
            url += "?" + urlencode(params)
        request = Request(url, headers={
            "Accept": "application/vnd.github+json",
            "Authorization": f"Bearer {self.token}",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "briskers-candidate-ci-gate",
            "Cache-Control": "no-cache",
        })
        try:
            with self.opener.open(
                request, timeout=min(REQUEST_TIMEOUT_SECONDS, remaining)
            ) as response:
                if response.status != 200:
                    raise GateError("Unexpected GitHub API response status")
                result = json.load(response)
        except HTTPError as error:
            raise GateError(f"GitHub API HTTP {error.code}; refusing to continue") from error
        except (URLError, TimeoutError, OSError, ValueError) as error:
            # Do not echo response bodies, headers or authentication values.
            raise GateError("GitHub API request/JSON failed; refusing to continue") from error
        if self.clock() >= self.deadline:
            raise GateError("Timed out waiting for required checks")
        if not isinstance(result, dict):
            raise GateError("Unexpected GitHub API response shape")
        return result


def require_current_head(api, context):
    ref = api.get(
        f"/repos/{context.repository}/git/ref/heads/{quote(context.branch, safe='')}"
    )
    target = ref.get("object")
    if (ref.get("ref") != f"refs/heads/{context.branch}"
            or not isinstance(target, dict)
            or target.get("type") != "commit"
            or target.get("sha") != context.sha):
        raise GateError("Candidate branch head changed or is invalid; refusing stale build")

    if context.verification_branch is not None:
        source = api.get(f"/repos/{context.repository}/git/ref/heads/{quote(context.verification_branch, safe='')}")
        target = source.get("object")
        if (source.get("ref") != f"refs/heads/{context.verification_branch}"
                or not isinstance(target, dict) or target.get("type") != "commit"
                or target.get("sha") != context.sha):
            raise GateError("Payroll verification source no longer matches this candidate commit")


def workflow_identity(api, context, filename, name):
    workflow = api.get(f"/repos/{context.repository}/actions/workflows/{filename}")
    if (workflow.get("path") != f".github/workflows/{filename}"
            or workflow.get("name") != name
            or workflow.get("state") != "active"):
        raise GateError(f"Unexpected or inactive required workflow: {filename}")
    return positive_integer(workflow.get("id"), f"{filename} workflow ID")


def validate_run(run, context, filename, name, workflow_id):
    if not isinstance(run, dict):
        raise GateError(f"Malformed run for {filename}")
    # GitHub may append @ref to path (including PR merge refs). Workflow ID and
    # path identify the workflow; source repository, branch and SHA are separate.
    path = run.get("path")
    if not isinstance(path, str) or path.split("@", 1)[0] != f".github/workflows/{filename}":
        raise GateError(f"Wrong workflow path for {filename}")
    # Bugs 38's existing pull request is merged. Its continuation branch
    # runs the same workflow files on push with the same exact-head checks.
    allowed_events = ALLOWED_EVENTS
    if (context.verification_branch == BUGS38_SOURCE_BRANCH or
            context.branch in {LAN_WIFI_ANDROID_BRANCH, BUGS38_CONSOLIDATED_BRANCH, BACKUP_512_CANDIDATE_BRANCH, PAYROLL_REPAYMENT_BRANCH, ESTIMATE_GROUPS_BRANCH, PAYROLL_DUPLICATE_DELETE_BRANCH, OFFLINE_DELETE_TEST_BRANCH} or
            (filename == GLORIA_RECOVERY_WORKFLOW[0]
             and context.branch == GLORIA_RECOVERY_BRANCH)):
        allowed_events = ALLOWED_EVENTS | {"push"}
    if (run.get("workflow_id") != workflow_id or run.get("name") != name
            or run.get("head_sha") != context.sha
            or run.get("head_branch") != (context.verification_branch or context.branch)
            or run.get("event") not in allowed_events):
        raise GateError(f"Wrong workflow, commit, branch or event for {filename}")
    for field in ("repository", "head_repository"):
        repository = run.get(field)
        if (not isinstance(repository, dict)
                or repository.get("full_name") != context.repository
                or repository.get("id") != context.repository_id):
            raise GateError(f"Wrong {field} for {filename}")
    for field in ("id", "run_number", "run_attempt"):
        positive_integer(run.get(field), f"{filename} {field}")
    status, conclusion = run.get("status"), run.get("conclusion")
    if status == "completed":
        if conclusion != "success":
            raise GateError(f"{filename} attempt {run['run_attempt']} did not succeed: {conclusion}")
        return True
    if status not in PENDING_STATUSES or conclusion is not None:
        raise GateError(f"Unexpected run state for {filename}: {status}/{conclusion}")
    return False


def latest_run(api, context, filename, name, workflow_id):
    result = api.get(
        f"/repos/{context.repository}/actions/workflows/{workflow_id}/runs",
        {"branch": context.verification_branch or context.branch, "head_sha": context.sha, "per_page": 100},
    )
    runs = result.get("workflow_runs")
    count = result.get("total_count")
    # Refuse incomplete/truncated lists rather than accidentally choosing an old
    # success. An isolated candidate should have far fewer than 100 runs/SHA.
    if (not isinstance(runs, list) or type(count) is not int
            or count != len(runs) or len(runs) > 100):
        raise GateError(f"Incomplete run list for {filename}")
    if not runs:
        return None
    # Validate identities for all results, but do not treat a superseded failure
    # as the outcome of a newer run. The live detail endpoint supplies that state.
    ids = set()
    for run in runs:
        identity = dict(run) if isinstance(run, dict) else {}
        identity.update(status="queued", conclusion=None)
        validate_run(identity, context, filename, name, workflow_id)
        if run["id"] in ids:
            raise GateError(f"Duplicate run ID for {filename}")
        ids.add(run["id"])
    candidate = max(runs, key=lambda run: (run["run_number"], run["id"]))
    # A known failure cannot be overridden by a contradictory detail response.
    # Rerun after GitHub reports the new attempt rather than reuse stale green.
    validate_run(candidate, context, filename, name, workflow_id)
    detail = api.get(f"/repos/{context.repository}/actions/runs/{candidate['id']}")
    succeeded = validate_run(detail, context, filename, name, workflow_id)
    if (detail["id"] != candidate["id"]
            or detail["run_number"] != candidate["run_number"]
            or detail["run_attempt"] < candidate["run_attempt"]):
        raise GateError(f"Stale or inconsistent run attempt for {filename}")
    return detail if succeeded else None


def wait_for_checks(api, context, *, timeout=MAX_WAIT_SECONDS, poll_interval=20,
                    clock=time.monotonic, sleep=time.sleep, log=print):
    if not 0 < timeout <= MAX_WAIT_SECONDS or not 0 < poll_interval <= 60:
        raise GateError("Invalid bounded polling configuration")
    deadline = clock() + timeout
    required_workflows = workflows_for_branch(context.branch)
    identities = {
        filename: workflow_identity(api, context, filename, name)
        for filename, name in required_workflows.items()
    }
    while clock() < deadline:
        require_current_head(api, context)
        successful = {}
        for filename, name in required_workflows.items():
            run = latest_run(api, context, filename, name, identities[filename])
            if run is not None:
                successful[filename] = run
        if len(successful) == len(required_workflows):
            # Re-list both workflows and re-read the current attempts. Neither
            # a fresh run nor a rerun may inherit the earlier green result.
            unchanged = True
            for filename, previous in successful.items():
                current = latest_run(api, context, filename,
                                     required_workflows[filename], identities[filename])
                if current is None:
                    unchanged = False
                    continue
                if (current["run_number"] < previous["run_number"]
                        or (current["id"] == previous["id"]
                            and current["run_attempt"] < previous["run_attempt"])):
                    raise GateError(f"Stale final run attempt for {filename}")
                unchanged &= (current["id"] == previous["id"]
                              and current["run_attempt"] == previous["run_attempt"])
            require_current_head(api, context)
            if unchanged and clock() < deadline:
                for filename, run in successful.items():
                    log(f"Verified {filename}: run {run['id']}, attempt {run['run_attempt']}, SHA {context.sha}")
                return
        remaining = deadline - clock()
        if remaining <= 0:
            break
        log(f"Waiting for both required current-SHA checks ({int(remaining)}s remaining)")
        sleep(min(poll_interval, remaining))
    raise GateError("Timed out: required current-SHA checks are missing or unfinished")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--timeout-seconds", type=int, default=MAX_WAIT_SECONDS)
    args = parser.parse_args()
    try:
        if not 0 < args.timeout_seconds <= MAX_WAIT_SECONDS:
            raise GateError("Timeout must be between 1 and 2400 seconds")
        sha = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
        subprocess.run(["git", "diff", "--quiet", "HEAD", "--"], check=True)
        context = context_from_environment(os.environ, sha)
        api = GitHubAPI(os.environ.get("GITHUB_TOKEN", ""),
                        api_url=os.environ.get("GITHUB_API_URL", ""),
                        deadline=time.monotonic() + args.timeout_seconds)
        wait_for_checks(api, context, timeout=args.timeout_seconds)
    except (GateError, subprocess.CalledProcessError) as error:
        print(f"ERROR: Candidate build gate closed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
