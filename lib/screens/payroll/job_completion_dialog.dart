import 'package:flutter/material.dart';

import '../../core/briskers_colors.dart';
import '../../core/work_status_colors.dart';
import '../../local/local_database_provider.dart';
import '../../services/device_owner_authorization.dart';
import '../../services/job_completion_review.dart';
import '../../services/local_payroll_repository.dart';
import 'owner_payroll_screen.dart';

typedef ApplyJobCompletion = Future<void> Function(
  Future<void> Function() saveJob,
);

ApplyJobCompletion? _completionAction(
  LocalPayrollRepository repository,
  JobCompletionReview? review,
) => review == null ? null : (saveJob) => review.complete(repository, saveJob);

Future<ApplyJobCompletion?> reviewJobCompletion(
  BuildContext context, {
  required String business,
  required String job,
  required bool isOwner,
  bool alwaysConfirm = false,
}) async {
  final identity = DeviceOwnerAuthorization.instance.currentIdentity();
  final repository = LocalPayrollRepository(
    localDatabase,
    business: business,
    owner: true,
    assertOwnerGrant: isOwner && identity != null
        ? () {
            if (!identity.matches(
              DeviceOwnerAuthorization.instance.currentIdentity(),
            )) {
              throw StateError(
                'The Owner session changed. Review the job again.',
              );
            }
          }
        : null,
  );
  final initial = await JobCompletionReview.load(repository, job);
  if (!context.mounted) return null;
  if (initial.tasks.isEmpty && !alwaysConfirm) {
    return _completionAction(repository, initial);
  }
  final confirmed = await showDialog<JobCompletionReview>(
    context: context,
    builder: (_) => _JobCompletionDialog(
      repository: repository,
      initial: initial,
      isOwner: isOwner,
    ),
  );
  return _completionAction(repository, confirmed);
}

class _JobCompletionDialog extends StatefulWidget {
  const _JobCompletionDialog({
    required this.repository,
    required this.initial,
    required this.isOwner,
  });

  final LocalPayrollRepository repository;
  final JobCompletionReview initial;
  final bool isOwner;

  @override
  State<_JobCompletionDialog> createState() => _JobCompletionDialogState();
}

class _JobCompletionDialogState extends State<_JobCompletionDialog> {
  late JobCompletionReview _review = widget.initial;
  bool _loading = false;
  bool _readFailed = false;

  Future<void> _refresh({String? taskId}) async {
    setState(() => _loading = true);
    try {
      if (taskId != null) {
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => OwnerPayrollScreen(
              businessId: widget.repository.business,
              jobId: _review.plan.job,
              initialTaskId: taskId,
              database: widget.repository.db,
            ),
          ),
        );
      }
      if (!mounted) return;
      final review = await JobCompletionReview.load(
        widget.repository,
        _review.plan.job,
      );
      if (mounted) {
        setState(() {
          _review = review;
          _readFailed = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _readFailed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tasks = _review.tasks;
    final canComplete =
        !_loading &&
        !_readFailed &&
        (tasks.isEmpty || (widget.isOwner && _review.canFinishAll));
    return AlertDialog(
      scrollable: true,
      backgroundColor: BriskersColors.surface,
      title: const Text('Is the repair work finished?'),
      content: SizedBox(
        width: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (tasks.isEmpty)
              const Text('Confirm that the repair work is finished.')
            else ...[
              Text(
                widget.isOwner
                    ? 'Review the unfinished service tasks before completing the job.'
                    : 'Ask the Owner to review the unfinished service tasks.',
              ),
              const SizedBox(height: 8),
              for (final task in tasks) ...[
                const Divider(height: 1),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(task.name),
                  subtitle: Text(task.mechanics),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        task.inProgress ? 'In Progress' : 'Open',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Color.alphaBlend(
                            Colors.black26,
                            task.inProgress
                                ? WorkStatusColors.progress
                                : WorkStatusColors.open,
                          ),
                        ),
                      ),
                      if (widget.isOwner)
                        const Icon(
                          Icons.chevron_right,
                          color: BriskersColors.jobs,
                        ),
                    ],
                  ),
                  onTap: _loading || !widget.isOwner
                      ? null
                      : () => _refresh(taskId: task.id),
                ),
              ],
              if (widget.isOwner && !_review.canFinishAll)
                const Text(
                  'Open the listed tasks to review assignments, hours, or saved progress.',
                ),
            ],
            if (_loading) const LinearProgressIndicator(),
            if (_readFailed)
              TextButton(
                onPressed: _loading ? null : _refresh,
                child: const Text('Could not refresh tasks. Retry'),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Keep Job Open'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: BriskersColors.jobs,
            foregroundColor: Colors.white,
          ),
          onPressed: canComplete ? () => Navigator.pop(context, _review) : null,
          child: Text(
            tasks.isEmpty ? 'Complete Job' : 'Complete Listed Tasks & Job',
          ),
        ),
      ],
    );
  }
}
