import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/briskers_i18n.dart';
import '../core/document_presentation.dart';
import '../core/owner_report_models.dart';
import 'employee_nickname_store.dart';
import 'job_task_summary.dart';
import 'local_invoice_closure.dart';
import 'local_job_work_date.dart';
import 'local_owner_reports.dart';
import 'local_payroll_repository.dart';
import 'local_task_schedule.dart';

enum CloseoutDestination { task, invoice, paymentReview, job }

typedef CloseoutLink = ({
  CloseoutDestination destination,
  String id,
  String? jobId,
});

typedef CloseoutItem = ({
  String title,
  String? dismissalId,
  ({String customer, String work})? invoiceInfo,
  String detail,
  CloseoutLink? link,
  ({String label, String code})? status,
});

CloseoutItem _item(
  String title, {
  String? dismissalId,
  ({String customer, String work})? invoiceInfo,
  String detail = '',
  CloseoutLink? link,
  ({String label, String code})? status,
}) => (
  title: title,
  dismissalId: dismissalId,
  invoiceInfo: invoiceInfo,
  detail: detail,
  link: link,
  status: status,
);

typedef CloseoutLaborGroup = ({
  String employeeId,
  String name,
  int remainingMinutes,
  Map<String, String> tasks,
});

typedef CloseoutInvoiceReview = ({
  List<CloseoutItem> ready,
  List<CloseoutItem> verify,
  bool available,
});

typedef ShopCloseout = ({
  DateTime loadedAt,
  DateTime friday,
  List<CloseoutItem> labor,
  List<CloseoutLaborGroup> laborGroups,
  CloseoutInvoiceReview invoiceReview,
  List<CloseoutItem> jobs,
  List<CloseoutItem> verify,
  bool payrollAvailable,
});

class LocalShopCloseout {
  LocalShopCloseout(this.reports);
  final LocalOwnerReports reports;

  static String _key(String business, String id) =>
      'closeout.zeroHours.v1.${jsonEncode([business, id])}';

  static Future<void> setDismissed(
    String business,
    String id, {
    required bool isOwner,
    required bool dismissed,
  }) async {
    if (!isOwner || business.isEmpty || id.isEmpty) {
      throw StateError('Owner access is required.');
    }
    final prefs = await SharedPreferences.getInstance();
    final key = _key(business, id);
    final saved = dismissed
        ? await prefs.setBool(key, true)
        : await prefs.remove(key);
    if (!saved) {
      await prefs.reload();
      throw StateError('Could not save closeout preference.');
    }
  }

  Future<ShopCloseout> load(
    String business, {
    required bool isOwner,
    DateTime? now,
    bool invoicesOnly = false,
  }) async {
    if (!isOwner || business.trim().isEmpty) {
      throw StateError('Owner access is required.');
    }
    final loadedAt = now ?? DateTime.now();
    final today = LocalJobWorkDate.today(now: loadedAt);
    final monday = DateTime(
      today.year,
      today.month,
      today.day - today.weekday + 1,
    );
    final friday = DateTime(monday.year, monday.month, monday.day + 4);
    final cutoff = today.isBefore(friday) ? today : friday;
    final data = await reports.load(business, isOwner: isOwner);
    final invoiceReview = await reviewInvoices(data, isOwner: isOwner);
    if (invoicesOnly) {
      return (
        loadedAt: loadedAt,
        friday: friday,
        labor: const <CloseoutItem>[],
        laborGroups: const <CloseoutLaborGroup>[],
        invoiceReview: invoiceReview,
        jobs: const <CloseoutItem>[],
        verify: const <CloseoutItem>[],
        payrollAvailable: false,
      );
    }
    final verify = <CloseoutItem>{
      for (final issue in data.readIssues) _item(issue),
    };
    final labor = <CloseoutItem>[];
    final laborByEmployee = <String, CloseoutLaborGroup>{};
    final jobs = <CloseoutItem>[];
    final jobsById = {for (final job in data.jobs) job['id']: job};
    final invoicesById = {
      for (final invoice in data.invoices) invoice['id']: invoice,
    };
    final activeJobs = data.jobs
        .where(
          (job) => !const {
            'closed',
            'completed',
            'complete',
            'done',
            'cancelled',
            'canceled',
          }.contains(_text(job['status']).toLowerCase()),
        )
        .toList();
    final overdueJobs = <String>{};
    final payroll = LocalPayrollRepository(
      reports.db,
      business: business,
      owner: isOwner,
    );
    var payrollAvailable = false;
    try {
      final laborIssues = <CloseoutItem>{};
      final work = await payroll.savedWorkForCloseout();
      final names = await EmployeeNicknameStore(
        database: reports.db,
      ).all(business);
      final ownerEmployeeId = data.ownerLaborProfile?.employeeId;
      work.sort(
        (a, b) =>
            _text(a['completed_date']).compareTo(_text(b['completed_date'])),
      );
      for (final row in work) {
        final jobId = _text(row['job_id']);
        if (!jobsById.containsKey(jobId)) continue;
        if (row['source_active'] != 0 &&
            LocalTaskSchedule.overdue(row, now: today)) {
          overdueJobs.add(jobId);
        }
        if ((ownerEmployeeId != null &&
                row['employee_id'] == ownerEmployeeId) ||
            row['state'] != 'Done' ||
            row['paid'] == 1 ||
            row['owner_prior_paid'] == 1 ||
            row['archived_labor'] == 1 ||
            row['duplicate_of_task_id'] != null) {
          continue;
        }
        final carry = LocalTaskSchedule.parse(row['carry_week']);
        final date = LocalTaskSchedule.parse(row['completed_date']);
        if ((carry?.isAfter(monday) ?? false) ||
            (date?.isAfter(cutoff) ?? false)) {
          continue;
        }
        final job = _label(row['job_number'], 'Job');
        final name =
            names[row['employee_id']] ??
            _label(row['employee_name'], 'Employee');
        final task = _laborTitle(row, invoicesById[row['invoice_id']]);
        final title = '$name · $job · $task';
        final minutes = reportInt(row['remaining_minutes']);
        if (row['source_active'] == 0 && row['assignment_conflict'] != 1) {
          continue;
        }
        final taskId = _text(row['task_id']);
        final link = taskId.isEmpty
            ? _link(CloseoutDestination.job, jobId)
            : _link(CloseoutDestination.task, taskId, jobId: jobId);
        final payrollRate = reportInt(
          row['payment_rate_cents'] ?? row['rate_cents'],
        );
        final employeeId = _text(row['employee_id']);
        final allocationId = _text(row['id']);
        final issues = [
          if (employeeId.isEmpty || allocationId.isEmpty)
            'Employee or payroll allocation missing',
          if (date == null) 'Completion date missing',
          if (minutes <= 0) 'No completed hours recorded',
          if (row['assignment_conflict'] == 1)
            'Mechanic assignment needs review',
          if (row['payroll_treatment'] == 'review')
            'Task marked for payroll review',
          if (minutes > 0 && reportInt(row['remaining_cents']) <= 0)
            if (payrollRate > 0)
              'Unpaid amount needs review'
            else
              'Payroll rate missing',
        ];
        if (issues.isNotEmpty) {
          String? dismissalId;
          // Only a standalone zero-hour warning can be hidden. A changed credit
          // or assignment must be reviewed again.
          if (issues.length == 1 &&
              minutes == 0 &&
              taskId.isNotEmpty &&
              row['actual_minutes'] == 0 &&
              row['paid_minutes'] == 0 &&
              row['estimated_minutes'] == 0 &&
              row['recorded_actual_minutes'] == 0 &&
              row['paid_cents'] == 0 &&
              row['credit_completed'] == 1) {
            dismissalId = jsonEncode([
              jobId,
              taskId,
              employeeId,
              allocationId,
              row['version'],
              row['completed_date'],
              row['source_line_id'],
            ]);
            final prefs = await SharedPreferences.getInstance();
            if (prefs.getBool(_key(business, dismissalId)) == true) continue;
          }
          laborIssues.add(
            _item(
              title,
              dismissalId: dismissalId,
              detail: '${issues.join(' · ')}.',
              link: link,
            ),
          );
          continue;
        }
        final carryover = date?.isBefore(monday) == true
            ? ' · Prior-week carryover'
            : '';
        final group = laborByEmployee[employeeId];
        final tasks = group?.tasks ?? <String, String>{};
        if (tasks.containsKey(allocationId)) continue;
        tasks[allocationId] = task;
        laborByEmployee[employeeId] = (
          employeeId: employeeId,
          name: name,
          remainingMinutes: (group?.remainingMinutes ?? 0) + minutes,
          tasks: tasks,
        );
        labor.add(
          _item(
            title,
            detail:
                '${(minutes / 60).toStringAsFixed(2)} unpaid hrs$carryover · Review in Payroll',
            link: link,
          ),
        );
      }
      verify.addAll(laborIssues);
      payrollAvailable = true;
    } catch (_) {
      labor.clear();
      laborByEmployee.clear();
      overdueJobs.clear();
      verify.add(
        _item(
          'Saved payroll could not be read. Verify completed labor in Payroll.',
        ),
      );
    }

    var progress = <String, JobTaskProgress>{};
    try {
      progress = await JobTaskSummary(reports.db).progressForJobs(
        business,
        activeJobs.map((job) => _text(job['id'])).toList(),
        readOnlyHistory: true,
      );
    } catch (_) {
      verify.add(
        _item(
          'Saved job task progress could not be read. Verify it from the Jobs list.',
        ),
      );
    }
    final ranked = <({int priority, CloseoutItem item})>[];
    for (final job in activeJobs) {
      final id = _text(job['id']);
      final tasks = progress[id];
      final unassigned =
          job['is_unassigned'] == 1 ||
          (_text(job['assigned_employee_id']).isEmpty &&
              _text(job['assigned_employee_name']).isEmpty);
      final complete =
          tasks != null && tasks.total > 0 && tasks.done == tasks.total;
      final overdue = overdueJobs.contains(id);
      final pendingRequests = reportInt(job['pending_request_count']);
      final statusCode = _text(job['status']);
      final status = jobStatusLabel(
        statusCode,
        _label(job['status_name'], _label(statusCode, 'Status missing')),
      );
      final reasons = [
        if (complete) 'All saved tasks done. Verify job completion',
        if (overdue) 'Overdue labor. Review next steps',
        if (unassigned) 'Review mechanic assignment',
        if (pendingRequests > 0) 'Review pending requests',
      ];
      if (reasons.isEmpty) reasons.add('Review what is holding the job open');
      ranked.add((
        priority: overdue
            ? 0
            : complete
            ? 1
            : unassigned || pendingRequests > 0
            ? 2
            : 3,
        item: _item(
          '${_label(job['job_number'], 'Job')} · ${_label(job['customer_name'], _label(job['title'], 'Customer'))}',
          detail: reasons.join(' · '),
          link: _link(CloseoutDestination.job, id),
          status: (label: status, code: statusCode),
        ),
      ));
    }
    ranked.sort((a, b) {
      final priority = a.priority.compareTo(b.priority);
      return priority == 0 ? a.item.title.compareTo(b.item.title) : priority;
    });
    jobs.addAll(ranked.map((row) => row.item));
    final laborGroups = laborByEmployee.values.toList()
      ..sort((a, b) {
        final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        return byName == 0 ? a.employeeId.compareTo(b.employeeId) : byName;
      });
    return (
      loadedAt: loadedAt,
      friday: friday,
      labor: labor,
      laborGroups: laborGroups,
      invoiceReview: invoiceReview,
      jobs: jobs,
      verify: verify.toList(),
      payrollAvailable: payrollAvailable,
    );
  }

  /// The same saved invoice checks drive Friday Closeout and Home.
  Future<CloseoutInvoiceReview> reviewInvoices(
    OwnerReportData data, {
    required bool isOwner,
  }) async {
    final business = data.business;
    if (!isOwner || business.trim().isEmpty) {
      throw StateError('Owner access is required.');
    }
    final closure = LocalInvoiceClosure(database: reports.db);
    final invoices = <CloseoutItem>[];
    final verify = <CloseoutItem>[];
    final jobsById = {for (final job in data.jobs) job['id']: job};
    final reviewIds = {
      for (final row in data.transactions)
        if (row['direction'] == 'income' &&
            row['_report_payment_review'] == true)
          _text(row['document_id'] ?? row['invoice_id']),
    };
    final invoiceNumbers = <String, int>{};
    for (final invoice in data.invoices) {
      final number = _text(invoice['document_number']);
      if (number.isNotEmpty) {
        invoiceNumbers.update(number, (count) => count + 1, ifAbsent: () => 1);
      }
    }
    for (final invoice in data.invoices) {
      final doc = DocumentPresentation({
        ...invoice,
        if (invoice['closed_at']?.toString() == '0') 'closed_at': null,
      });
      if (doc.isClosed ||
          const {
            'void',
            'voided',
            'cancelled',
            'canceled',
            'deleted',
          }.contains(doc.rawStatus)) {
        continue;
      }
      final hint = _text(
        invoice['display_status_code'],
      ).toLowerCase().replaceAll(' ', '_');
      final total = doc.totalCents;
      final received = reportInt(invoice['_received_cents']);
      final hasPaidHint =
          const {'paid', 'pending_close', 'pendingclose'}.contains(hint) ||
          doc.rawStatus == 'paid';
      final number = _text(
        invoice['document_number'],
      ).replaceFirst(RegExp(r'^(?:#|I-)'), '');
      final jobNumber = _text(jobsById[invoice['job_id']]?['job_number']);
      final title = [
        number.isEmpty ? 'Invoice (number missing)' : 'Invoice #$number',
        if (jobNumber.isNotEmpty) jobNumber,
      ].join(' · ');
      final id = _text(invoice['id']);
      final link = _link(CloseoutDestination.invoice, id);
      if (!doc.requiresReconciliation &&
          !hasPaidHint &&
          !(total != null && total > 0 && received >= total) &&
          !doc.fullyCovered) {
        continue;
      }
      final job = jobsById[invoice['job_id']];
      final name = _text(invoice['customer_name']);
      final invoiceInfo = (
        customer: name.isEmpty || name == 'Customer'
            ? _label(job?['customer_name'], 'Customer name unavailable')
            : name,
        work: _workSummary(invoice, job),
      );
      if (doc.requiresReconciliation || reviewIds.contains(id)) {
        final paymentReview = reviewIds.contains(id);
        verify.add(
          _item(
            title,
            invoiceInfo: invoiceInfo,
            detail: paymentReview
                ? 'Review the receipt and its ledger entry.'
                : 'Check the saved receipts and amounts in Payments.',
            link: paymentReview
                ? _link(CloseoutDestination.paymentReview, id)
                : link,
          ),
        );
        continue;
      }
      if ((invoiceNumbers[_text(invoice['document_number'])] ?? 0) > 1) {
        verify.add(
          _item(
            title,
            invoiceInfo: invoiceInfo,
            detail: 'Verify the duplicate invoice number.',
            link: link,
          ),
        );
        continue;
      }
      try {
        final previews = await closure.preview(business, [
          id,
        ], isOwner: isOwner);
        if (previews.containsKey(id)) {
          invoices.add(
            _item(
              title,
              invoiceInfo: invoiceInfo,
              detail: '\$0.00 balance',
              link: link,
              status: (label: 'Paid', code: 'paid'),
            ),
          );
        }
      } on StateError catch (error) {
        verify.add(
          _item(
            title,
            invoiceInfo: invoiceInfo,
            detail: error.message,
            link: link,
          ),
        );
      } catch (_) {
        verify.add(
          _item(
            title,
            invoiceInfo: invoiceInfo,
            detail: 'Verify the saved receipt details before closing.',
            link: link,
          ),
        );
      }
    }

    return (
      ready: invoices,
      verify: verify,
      available: !data.readIssues.contains(
        'Saved financial records could not be read.',
      ),
    );
  }

  static String _text(Object? value) => value?.toString().trim() ?? '';

  static CloseoutLink? _link(
    CloseoutDestination destination,
    String id, {
    String? jobId,
  }) => id.isEmpty ? null : (destination: destination, id: id, jobId: jobId);

  static String _workSummary(ReportRow invoice, ReportRow? job) {
    final lines = invoice['lines'] ?? invoice['items'];
    final descriptions = <String>{};
    if (lines is List) {
      for (final line in lines.whereType<Map>()) {
        final kind = _text(line['line_kind'] ?? line['type'] ?? line['kind']);
        if (kind.toLowerCase() != 'labor') continue;
        final text = _label(
          line['description'],
          _text(line['name']),
        ).replaceAll(RegExp(r'\s+'), ' ');
        if (text.isNotEmpty && text.toLowerCase() != 'labor') {
          descriptions.add(text);
        }
        if (descriptions.length == 3) break;
      }
    }
    if (descriptions.isNotEmpty) {
      return descriptions.take(2).join(' · ') +
          (descriptions.length > 2 ? ' …' : '');
    }
    final title = _text(job?['title']);
    return title.isEmpty ? 'Work description unavailable' : 'Job: $title';
  }

  static String _laborTitle(ReportRow work, ReportRow? invoice) {
    final fallback = _label(
      work['task_name'],
      _label(work['description'], 'Labor'),
    );
    final sourceLine = work['source_line_id'];
    final rawLines = invoice?['lines'] ?? invoice?['items'];
    if (work['source_kind'] != 'invoice' ||
        sourceLine is! String ||
        sourceLine.isEmpty ||
        invoice?['job_id'] != work['job_id'] ||
        rawLines is! List) {
      return fallback;
    }
    final matches = rawLines
        .whereType<Map>()
        .where((line) => line['id'] == sourceLine)
        .take(2)
        .toList();
    if (matches.length != 1) return fallback;
    final line = matches.single;
    // The agenda labels billed work from its saved invoice. Task-specific
    // names and descriptions remain available in Tasks and Payroll.
    return _label(line['description'], _label(line['name'], fallback));
  }

  static String _label(Object? value, String fallback) =>
      _text(value).isEmpty ? fallback : _text(value);
}
