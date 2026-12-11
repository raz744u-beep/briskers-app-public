import 'dart:math' as math;

import '../services/invoice_labor_work_summary.dart';

part 'owner_report_period.dart';

typedef ReportRow = Map<String, dynamic>;
const _historicalLaborYear = 2026;
const _historicalLaborBillingRate = 15000;
const _historicalLaborCostRate = 4000;

const ownerReportPaymentMatchToleranceCents = 2;

typedef ReportPaymentMatch = ({
  String invoiceId,
  String receiptId,
  String transactionId,
  String date,
  int receiptCents,
  int ledgerCents,
});

enum OwnerReportMetric {
  income('Income Received', 'Money received in the selected period.'),
  expenses('Total Expenses', 'Recorded expenses in the selected period.'),
  net('Net Profit', 'Cash basis: received income less recorded expenses.'),
  sales(
    'Sales Excl. Tax',
    'Sales excluding tax on verified fully paid invoices dated in the selected period.',
  ),
  projected(
    'Projected Net Income',
    'Current open jobs: sales excluding tax, less recorded job expenses and all assigned mechanic labor. Before unallocated shop overhead and costs not yet recorded.',
  ),
  openJobs('Open Jobs', 'Current active jobs, independent of the date filter.'),
  averageSale(
    'Average Paid Sale',
    'Average sales excluding tax for verified fully paid invoices dated in the selected period.',
  ),
  salesTax(
    'Tax on Paid Invoices',
    'Saved invoice tax on verified fully paid invoices dated in the selected period.',
  ),
  grossSales(
    'Sales Incl. Tax',
    'Total including tax on verified fully paid invoices dated in the selected period.',
  ),
  billedSales(
    'Invoiced Sales Excl. Tax',
    'Billed invoice sales excluding tax, by original invoice date, including unpaid invoices.',
  ),
  billedTax(
    'Tax Billed',
    'Sales tax billed on invoices by original invoice date, including unpaid invoices.',
  ),
  billedGross(
    'Invoiced Total',
    'Total billed invoices including tax, by original invoice date.',
  ),
  balanceDue(
    'Balance Due',
    'Verified outstanding balances on invoices dated in the selected period.',
  ),
  averageJobProfit(
    'Average Profit per Job',
    'Average profit on included invoiced jobs in the selected period, before shop overhead.',
  ),
  jobProfitMargin(
    'Job Profit Margin',
    'Profit as a percentage of sales on included invoiced jobs, before shop overhead.',
  );

  const OwnerReportMetric(this.label, this.description);
  final String label, description;
  bool get isCount => this == openJobs;
  bool get isJobProfitability => this == averageJobProfit || this == jobProfitMargin;
  static const defaults = [income, expenses, net, sales];
  static const overviewDefaults = [...defaults, averageJobProfit, jobProfitMargin];
}

typedef ReportCashTotals = ({int? income, int? expenses, int? net});
typedef ReportCashMonth = ({DateTime month, ReportCashTotals totals});
typedef ReportCashBreakdown = ({
  List<ReportCashMonth> months,
  ReportCashTotals totals,
  int days,
});

enum ReportGrouping { monthly, quarterly, yearly }

class ReportPeriod {
  const ReportPeriod(this.start, this.end, {this.preset = 'custom'});
  final DateTime start, end;
  final String preset;
  static const registerPresets = {
    'thisMonth': 'This Month',
    'lastMonth': 'Last Month',
    'last3Months': 'Last 3 Months',
    'last6Months': 'Last 6 Months',
    'thisYear': 'This Year',
  };

  static DateTime day(DateTime d) => DateTime(d.year, d.month, d.day);
  factory ReportPeriod.preset(String code, DateTime now) {
    final today = day(now);
    return switch (code) {
      'lastMonth' => ReportPeriod(
        DateTime(now.year, now.month - 1),
        DateTime(now.year, now.month, 0),
        preset: code,
      ),
      '30days' => ReportPeriod(
        DateTime(today.year, today.month, today.day - 29),
        today,
        preset: code,
      ),
      '60days' => ReportPeriod(
        DateTime(today.year, today.month, today.day - 59),
        today,
        preset: code,
      ),
      '90days' => ReportPeriod(
        DateTime(today.year, today.month, today.day - 89),
        today,
        preset: code,
      ),
      'last3Months' => ReportPeriod(
        DateTime(today.year, today.month - 2), today, preset: code,
      ),
      'last6Months' => ReportPeriod(
        DateTime(today.year, today.month - 5), today, preset: code,
      ),
      'thisYear' => ReportPeriod(DateTime(now.year), today, preset: code),
      'allSaved' => ReportPeriod(DateTime(1), today, preset: code),
      _ => ReportPeriod(
        DateTime(now.year, now.month),
        today,
        preset: 'thisMonth',
      ),
    };
  }
  bool contains(Object? raw) => containsDate(reportDate(raw));
  bool containsDate(DateTime? date) {
    if (date == null) return false;
    int key(DateTime d) => d.year * 10000 + d.month * 100 + d.day;
    final value = key(date);
    return value >= key(start) && value <= key(end);
  }

  ReportPeriod shift(int direction) {
    if (preset == 'thisMonth' ||
        preset == 'lastMonth' ||
        (start.day == 1 &&
            end.day == DateTime(end.year, end.month + 1, 0).day)) {
      final first = DateTime(start.year, start.month + direction);
      return ReportPeriod(first, DateTime(first.year, first.month + 1, 0));
    }
    final days =
        DateTime.utc(
          end.year,
          end.month,
          end.day,
        ).difference(DateTime.utc(start.year, start.month, start.day)).inDays +
        1;
    return ReportPeriod(
      DateTime(start.year, start.month, start.day + days * direction),
      DateTime(end.year, end.month, end.day + days * direction),
    );
  }
}

// Business dates keep their written calendar day, including ISO timestamps
// with an explicit offset. Parsing the timestamp first would move late-night
// receipts into tomorrow when the device or CI runs in UTC.
final _reportDatePattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})(?:$|[T ])');
DateTime? reportDate(Object? raw) {
  final match = _reportDatePattern.firstMatch(raw?.toString() ?? '');
  if (match == null) return null;
  final year = int.parse(match[1]!),
      month = int.parse(match[2]!),
      day = int.parse(match[3]!);
  if (month < 1 ||
      month > 12 ||
      day < 1 ||
      day > DateTime(year, month + 1, 0).day) {
    return null;
  }
  return DateTime(year, month, day);
}

int? reportCents(Object? raw) {
  final n = raw is num ? raw : num.tryParse(raw?.toString() ?? '');
  return n == null || !n.isFinite || !(n * 100).isFinite
      ? null
      : (n * 100).round();
}

int reportInt(Object? raw) => int.tryParse(raw?.toString() ?? '') ?? 0;
double reportNumber(Object? raw) =>
    num.tryParse(raw?.toString() ?? '')?.toDouble() ?? 0;
bool reportVoided(ReportRow row) =>
    row['sync_state'] == 'reversed' ||
    const {
      'void',
      'voided',
      'deleted',
      'cancelled',
      'canceled',
    }.contains(row['status']?.toString().toLowerCase());

class ReportJobFigure {
  const ReportJobFigure({
    required this.job,
    required this.sales,
    required this.expenses,
    required this.labor,
    required this.issues,
    this.invoices = const [],
    this.invoiceIssues = const {},
    this.estimatedLabor = false,
  });
  final ReportRow job;
  final int? sales, expenses, labor;
  final List<String> issues;
  final List<ReportRow> invoices;
  final Map<Object, Set<String>> invoiceIssues;
  final bool estimatedLabor;
  int? get profit => sales == null || expenses == null || labor == null
      ? null
      : sales! - expenses! - labor!;
}

const ownerLaborEstimateRateCents = 4000;

typedef OwnerLaborProfile = ({String employeeId, int rateCents, DateTime linkedOn});
typedef OwnerLaborMatch = ({
  ReportRow invoice,
  String lineId,
  OwnerLaborEstimate estimate,
});

typedef OwnerLaborEstimate = ({String? allocationId, int minutes});
typedef OwnerLaborOption = ({
  String lineId,
  String? allocationId,
  String description,
  String? assignee,
  double suggestedHours,
});

typedef ReportJobProfitExclusion = ({
  ReportRow? job,
  List<ReportRow> invoices,
  List<String> reasons,
  Map<Object, Set<String>> invoiceIssues,
});

class ReportJobProfitability {
  const ReportJobProfitability({
    required this.invoicedJobs,
    required this.includedJobs,
    required this.sales,
    required this.profit,
    required this.excludedJobs,
    required this.estimatedJobs,
  });

  final int invoicedJobs, includedJobs, sales, profit, estimatedJobs;
  final List<ReportJobProfitExclusion> excludedJobs;

  int? get averageProfit =>
      includedJobs == 0 ? null : (profit / includedJobs).round();
  double? get margin => sales <= 0 ? null : profit * 100 / sales;
}

typedef _InvoiceItemKey = (Object, Object);
typedef _PurchaseDescriptionKey = (bool, Object, String);
typedef _ReceiptItemMatch = ({ReportRow expense, Map<_InvoiceItemKey, int> costs});

class CustomerReportRow {
  CustomerReportRow(this.id, this.name);
  final String id, name;
  int sales = 0, balance = 0, invoices = 0;
  int? profit = 0;
  bool newCustomer = false, salesKnown = true, balanceKnown = true;
  double? get margin =>
      !salesKnown || profit == null || sales <= 0 ? null : profit! * 100 / sales;
  final Set<String> jobs = {};
  final List<ReportRow> documents = [];
}

class ItemReportRow {
  ItemReportRow(this.id, this.name, this.labor, {this.discount = false});
  final String id, name;
  final bool labor, discount;
  double quantity = 0;
  int revenue = 0;
  int lineCount = 0;
  int linesWithRecordedCost = 0;
  int linesMatchedToReceipts = 0;
  int recordedCost = 0;
  int revenueWithRecordedCost = 0;
  int? get cost => linesWithRecordedCost == lineCount ? recordedCost : null;
  bool get hasPartialCosts => cost == null && linesWithRecordedCost > 0;
  int get profitWithRecordedCost => revenueWithRecordedCost - recordedCost;
  double? get marginWithRecordedCost => revenueWithRecordedCost <= 0
      ? null
      : profitWithRecordedCost * 100 / revenueWithRecordedCost;
  int get unitCount => quantity.round();
  int? get profit => cost == null ? null : revenue - cost!;
  double? get margin =>
      profit == null || revenue <= 0 ? null : profit! * 100 / revenue;
  final Set<String> invoiceIds = {};
}

class OwnerReportSummary {
  const OwnerReportSummary(this.values, this.issues, this.invoices);
  final Map<OwnerReportMetric, int?> values;
  final List<String> issues;
  final List<ReportRow> invoices;
}

/// A consistent snapshot read from the on-device database. Calculation is
/// separate from I/O and never edits invoice, payment or payroll records.
class OwnerReportData {
  OwnerReportData({
    required this.business,
    required List<ReportRow> invoices,
    required List<ReportRow> transactions,
    required List<ReportRow> jobs,
    required List<ReportRow> expenses,
    required List<ReportRow> labor,
    this.readIssues = const [],
    this.ownerLaborEstimates = const {},
    this.ownerLaborProfile,
  }) : invoices = _unique(
         invoices.where(
           (r) =>
               _scope(r, business) &&
               r['kind'] == 'invoice' &&
               !reportVoided(r),
         ),
       ),
       transactions = _unique(
         transactions.where((r) => _scope(r, business) && !reportVoided(r)),
       ),
       jobs = _unique(
         jobs.where((r) => _scope(r, business) && !reportVoided(r)),
       ),
       expenses = expenses
           .where((r) => _scope(r, business) && !reportVoided(r))
           .toList(),
       labor = labor.where((r) => _scope(r, business)).toList();
  final String business;
  final List<ReportRow> invoices, transactions, jobs, expenses, labor;
  final List<String> readIssues;
  final Map<(String, String), OwnerLaborEstimate> ownerLaborEstimates;
  final OwnerLaborProfile? ownerLaborProfile;
  int get ownerLaborRateCents =>
      ownerLaborProfile?.rateCents ?? ownerLaborEstimateRateCents;

  late final Map<Object?, List<ReportRow>> _laborByJob = () {
    final result = <Object?, List<ReportRow>>{};
    for (final row in labor) {
      (result[row['job_id']] ??= []).add(row);
    }
    return result;
  }();

  static Object? _laborSourceLine(ReportRow row) =>
      row['source_line_id'] ?? row['labor_line_id'];

  List<OwnerLaborOption> ownerLaborOptions(ReportRow invoice) {
    final job = invoice['job_id'];
    final invoiceId = invoice['id'];
    final raw = invoice['lines'];
    if (job == null || invoiceId == null || raw is! List) return const [];
    final lines = raw.whereType<Map>().where(isInvoiceLaborLine).toList();
    final lineIds = <String, int>{};
    for (final line in lines) {
      final id = line['id']?.toString() ?? '';
      if (id.isNotEmpty) lineIds.update(id, (count) => count + 1, ifAbsent: () => 1);
    }
    final credits = _laborByJob[job] ?? const [];
    final ambiguous = credits.any((row) =>
        row['invoice_id'] == null ||
        (row['invoice_id'] == invoiceId &&
            !lineIds.containsKey(_laborSourceLine(row)?.toString())));
    final options = <OwnerLaborOption>[];
    for (final line in lines) {
      final lineId = line['id']?.toString() ?? '';
      if (lineIds[lineId] != 1) continue;
      final detail = line['description']?.toString().trim() ?? '';
      final description = detail.isEmpty
          ? (line['name']?.toString() ?? 'Labor')
          : detail;
      final billed = reportNumber(line['quantity']);
      final billedHours = billed.isFinite && billed > 0 ? billed : 0.0;
      final linked = credits.where((row) => row['invoice_id'] == invoiceId &&
          _laborSourceLine(row)?.toString() == lineId).toList();
      if (linked.isEmpty && !ambiguous) {
        options.add((lineId: lineId, allocationId: null, description: description,
          assignee: null, suggestedHours: billedHours));
      }
      for (final row in linked) {
        final allocation = row['allocation_id']?.toString();
        final profile = ownerLaborProfile;
        final savedName = row['saved_employee_name']?.toString().trim() ?? '';
        final assignee = savedName.isNotEmpty ? savedName :
            profile != null && row['employee_id'] == profile.employeeId ? 'My labor' : '';
        if (allocation == null || allocation.isEmpty || assignee.isEmpty ||
            (profile != null && row['employee_id'] != profile.employeeId) ||
            row['source_active'] == 0 || row['duplicate_of_task_id'] != null ||
            row['owner_prior_paid'] == 1 || row['paid_operation_id'] != null ||
            reportInt(row['paid_minutes']) != 0 || reportInt(row['paid_cents']) != 0) {
          continue;
        }
        final actual = reportInt(row['actual_minutes']);
        final planned = reportInt(row['estimated_minutes']);
        options.add((lineId: lineId, allocationId: allocation, description: description,
          assignee: assignee, suggestedHours: actual > 0 ? actual / 60 :
            planned > 0 ? planned / 60 : linked.length == 1 ? billedHours : 0.0));
      }
    }
    return options;
  }

  bool _isNewOwnerLaborInvoice(ReportRow invoice, OwnerLaborProfile profile) {
    final date = dateOf(invoice['document_date']);
    if (date == null) return false;
    final linked = profile.linkedOn;
    final linkedDay = DateTime(linked.year, linked.month, linked.day);
    if (date != linkedDay) return date.isAfter(linkedDay);
    final rawCreated = invoice['created_at'];
    final created = rawCreated is int && rawCreated.abs() <= 8640000000000
        ? DateTime.fromMillisecondsSinceEpoch(rawCreated * 1000)
        : DateTime.tryParse(rawCreated?.toString() ?? '');
    return created != null && created.isAfter(linked);
  }

  List<OwnerLaborMatch> _matchedOwnerLabor(ReportRow invoice) {
    final profile = ownerLaborProfile;
    if (profile == null) return const [];
    final invoiceId = invoice['id']?.toString();
    final credits = _laborByJob[invoice['job_id']] ?? const [];
    final active = credits.where((row) => row['source_active'] != 0 &&
        row['duplicate_of_task_id'] == null).toList();
    final matches = <OwnerLaborMatch>[];
    for (final option in ownerLaborOptions(invoice)) {
      final allocation = option.allocationId;
      if (allocation == null ||
          ownerLaborEstimates.containsKey((invoiceId, option.lineId))) {
        continue;
      }
      final linked = active.where((r) => r['invoice_id'] == invoice['id'] &&
          _laborSourceLine(r)?.toString() == option.lineId).toList();
      final ownerRows = linked.where((r) => r['employee_id'] == profile.employeeId);
      if (ownerRows.length != 1 || ownerRows.single['allocation_id'] != allocation ||
          ownerRows.single['completed'] != 1 ||
          active.any((row) => row['invoice_id'] == null &&
              row['employee_id'] == profile.employeeId)) {
        continue;
      }
      var minutes = reportInt(ownerRows.single['actual_minutes']);
      if (minutes <= 0 && linked.length == 1) {
        final lines = (invoice['lines'] as List).whereType<Map>();
        final line = lines.firstWhere((line) => line['id']?.toString() == option.lineId);
        final billedMinutes = reportNumber(line['quantity']) * 60;
        if (billedMinutes.isFinite && billedMinutes > 0 && billedMinutes <= 0x7fffffff) {
          minutes = billedMinutes.round();
        }
      }
      if (minutes > 0 && minutes <= 0x7fffffff) {
        matches.add((invoice: invoice, lineId: option.lineId,
          estimate: (allocationId: allocation, minutes: minutes)));
      }
    }
    return matches;
  }

  late final ({List<OwnerLaborMatch> ready, List<ReportRow> review})
      historicalOwnerLabor = () {
    final profile = ownerLaborProfile;
    final ready = <OwnerLaborMatch>[];
    final review = <ReportRow>[];
    if (profile == null) return (ready: ready, review: review);
    for (final invoice in invoices) {
      final date = dateOf(invoice['document_date']);
      final credits = _laborByJob[invoice['job_id']] ?? const [];
      final outstanding = credits.where((row) {
        final line = _laborSourceLine(row)?.toString();
        return row['employee_id'] == profile.employeeId &&
            row['source_active'] != 0 && row['duplicate_of_task_id'] == null &&
            row['owner_prior_paid'] != 1 && row['paid_operation_id'] == null &&
            reportInt(row['paid_minutes']) == 0 && reportInt(row['paid_cents']) == 0 &&
            (row['invoice_id'] == invoice['id'] || row['invoice_id'] == null) &&
            !ownerLaborEstimates.containsKey((invoice['id'].toString(), line));
      }).toList();
      if (outstanding.isEmpty) continue;

      final matches = date == null ? <OwnerLaborMatch>[] : _matchedOwnerLabor(invoice);
      if (date != null && !_isNewOwnerLaborInvoice(invoice, profile)) {
        ready.addAll(matches);
      }
      if (outstanding.any((row) => !matches.any(
          (match) => match.estimate.allocationId == row['allocation_id']))) {
        review.add(invoice);
      }
    }
    return (ready: ready, review: review);
  }();

  static bool _scope(ReportRow r, String b) =>
      r['business_id'] == null || r['business_id'] == b;
  static List<ReportRow> _unique(Iterable<ReportRow> rows) => {
    for (final r in rows)
      if ((r['id']?.toString() ?? '').isNotEmpty) r['id'].toString(): r,
  }.values.toList();
  late final List<ReportRow> openJobs = jobs.where((r) {
    if (const {
      'closed',
      'completed',
      'complete',
      'done',
      'cancelled',
      'canceled',
    }.contains(r['status']?.toString().toLowerCase())) {
      return false;
    }
    final docs = invoices.where((d) => d['job_id'] == r['id']).toList();
    return docs.isEmpty ||
        !docs.every(
          (d) =>
              (d['closed_at'] != null &&
                  !const {'', '0'}.contains(d['closed_at'].toString())) ||
              d['status'] == 'closed',
        );
  }).toList();
  final _dates = <String, DateTime?>{};
  DateTime? dateOf(Object? raw) =>
      _dates.putIfAbsent(raw?.toString() ?? '', () => reportDate(raw));
  bool inPeriod(ReportPeriod p, Object? raw) => p.containsDate(dateOf(raw));
  List<ReportRow> invoicesIn(ReportPeriod p) =>
      invoices.where((r) => inPeriod(p, r['document_date'])).toList();
  static int? salesOf(ReportRow r) {
    final gross = reportCents(r['total_amount']);
    final tax = reportInvoiceTax(r);
    return gross == null || tax == null ? null : gross - tax;
  }

  static int? _sum(Iterable<int?> values) {
    var total = 0;
    for (final value in values) {
      if (value == null) return null;
      total += value;
    }
    return total;
  }

  List<ReportPeriodEntry>? _paymentEntries;
  final _paidTotals = <String, ReportPeriodTotals>{};
  final _summaries = <String, OwnerReportSummary>{};
  OwnerReportSummary summary(ReportPeriod p) => _summaries.putIfAbsent(
    '${p.start.toIso8601String()}:${p.end.toIso8601String()}',
    () => _summary(p),
  );
  late final _undatedIncome = transactions.any(
    (row) => row['direction'] == 'income' && dateOf(row['transaction_date']) == null,
  );
  late final _undatedExpense = transactions.any(
    (row) => row['direction'] == 'expense' && dateOf(row['transaction_date']) == null,
  );

  ReportCashTotals _cashTotals(List<ReportRow> rows) {
    int? amount(ReportRow row) => reportCents(
      row['direction'] == 'income' &&
              row['reporting_status'] == 'verified' &&
              row['reporting_amount'] != null
          ? row['reporting_amount']
          : row['amount'],
    );
    final unavailable = readIssues.contains('Saved financial records could not be read.');
    final income = unavailable || _undatedIncome ||
            rows.any((row) => row['_report_payment_review'] == true)
        ? null
        : _sum(rows.where((row) => row['direction'] == 'income').map(amount));
    final expenses = unavailable || _undatedExpense
        ? null
        : _sum(rows.where((row) => row['direction'] == 'expense').map(amount));
    return (
      income: income,
      expenses: expenses,
      net: income == null || expenses == null ? null : income - expenses,
    );
  }

  final _cashBreakdowns = <(DateTime, DateTime), ReportCashBreakdown>{};

  ReportCashBreakdown cashBreakdown(ReportPeriod period) => _cashBreakdowns.putIfAbsent(
    (period.start, period.end),
    () {
      final byMonth = <(int, int), List<ReportRow>>{};
      for (final row in transactions) {
        final date = dateOf(row['transaction_date']);
        if (date != null && period.containsDate(date)) {
          (byMonth[(date.year, date.month)] ??= []).add(row);
        }
      }
      final months = <ReportCashMonth>[];
      final firstMonth = DateTime(period.start.year, period.start.month);
      for (var month = DateTime(period.end.year, period.end.month);
          !month.isBefore(firstMonth);
          month = DateTime(month.year, month.month - 1)) {
        months.add((
          month: month,
          totals: _cashTotals(byMonth[(month.year, month.month)] ?? const []),
        ));
      }
      final start = DateTime.utc(period.start.year, period.start.month, period.start.day);
      final end = DateTime.utc(period.end.year, period.end.month, period.end.day);
      return (
        months: List.unmodifiable(months),
        days: end.difference(start).inDays + 1,
        totals: (
          income: _sum(months.map((month) => month.totals.income)),
          expenses: _sum(months.map((month) => month.totals.expenses)),
          net: _sum(months.map((month) => month.totals.net)),
        ),
      );
    },
  );

  OwnerReportSummary _summary(ReportPeriod p) {
    final selected = invoicesIn(p);
    final financial = transactions.where((row) => inPeriod(p, row['transaction_date'])).toList();
    final cash = _cashTotals(financial);
    final ambiguousIncome = financial.any((row) => row['_report_payment_review'] == true);
    final undatedInvoices = invoices.any(
      (r) => dateOf(r['document_date']) == null,
    );
    final billedSales = undatedInvoices ? null : _sum(selected.map(salesOf));
    final paidRegister = OwnerReportPeriod(this, p, ReportTransactionBasis.invoices);
    final collected = _paidTotals.putIfAbsent(
      '${p.start.toIso8601String()}:${p.end.toIso8601String()}',
      () => paidRegister.paidInvoiceTotals,
    );
    final paidInvoiceCount = paidRegister.paidInvoices.length;
    final forecast = openJobForecast;
    final issues = <String>{...readIssues};
    if (ambiguousIncome) {
      issues.add(
        'Some payment entries need review before income can be totaled. Open period transactions for details.',
      );
    }
    if (_undatedIncome || _undatedExpense) {
      issues.add(
        'Some saved transactions have no date; period totals need review.',
      );
    }
    if (undatedInvoices) {
      issues.add(
        'Some saved invoices have no invoice date; invoiced sales totals need review.',
      );
    }
    final missing = selected.where((r) => salesOf(r) == null).length;
    if (missing > 0) {
      issues.add(
        '$missing invoice(s) are missing saved totals or tax details.',
      );
    }
    return OwnerReportSummary(
      {
        OwnerReportMetric.income: cash.income,
        OwnerReportMetric.expenses: cash.expenses,
        OwnerReportMetric.net: cash.net,
        OwnerReportMetric.sales: collected.net,
        OwnerReportMetric.grossSales: collected.gross,
        OwnerReportMetric.billedSales: billedSales,
        OwnerReportMetric.billedTax: undatedInvoices
            ? null
            : _sum(selected.map(reportInvoiceTax)),
        OwnerReportMetric.billedGross: undatedInvoices
            ? null
            : _sum(selected.map((r) => reportCents(r['total_amount']))),
        OwnerReportMetric.projected: forecast.included == forecast.total
            ? forecast.subtotal : null,
        OwnerReportMetric.openJobs: forecast.total,
        OwnerReportMetric.balanceDue: paidRegister.unavailable ? null
            : paidRegister.entries.fold<int>(0, (sum, row) => sum + (row.amountDue ?? 0)),
        OwnerReportMetric.averageSale: collected.net == null
            ? null
            : paidInvoiceCount == 0
            ? 0
            : (collected.net! / paidInvoiceCount).round(),
        OwnerReportMetric.salesTax: collected.tax,
      },
      issues.toList(),
      selected,
    );
  }

  final Map<String, ReportJobFigure> _figures = {};
  late final ({int total, int included, int? subtotal}) openJobForecast = () {
    final amounts = openJobs
        .map((job) => jobFigure(job, projected: true).profit)
        .whereType<int>()
        .toList();
    return (
      total: openJobs.length,
      included: amounts.length,
      subtotal: amounts.isEmpty && openJobs.isNotEmpty
          ? null : amounts.fold<int>(0, (total, amount) => total + amount),
    );
  }();

  ReportJobFigure jobFigure(
    ReportRow job, {
    required bool projected,
    bool estimateHistoricalLabor = false,
  }) =>
      _figures.putIfAbsent(
        '${job['id']}:$projected:$estimateHistoricalLabor',
        () => _jobFigure(job, projected, estimateHistoricalLabor),
      );
  ReportJobFigure _jobFigure(
    ReportRow job, bool projected, bool estimateHistoricalLabor,
  ) {
    final id = job['id']?.toString();
    final docs = invoices.where((r) => r['job_id'] == id).toList();
    final ids = docs.map((r) => r['id']).toSet();
    final issues = <String>[];
    final invoiceIssues = <Object, Set<String>>{};
    void flagInvoice(Object? id, String message) {
      if (id != null && ids.contains(id)) {
        invoiceIssues.putIfAbsent(id, () => {}).add(message);
      }
    }
    final sales = docs.isEmpty ? null : _sum(docs.map(
      (doc) => projected && doc['_uncollectible_cents'] != null ? 0 : salesOf(doc),
    ));
    if (sales == null) issues.add('Sales or tax details are not recorded.');
    for (final doc in docs) {
      if (projected && doc['_uncollectible_cents'] != null) continue;
      if (salesOf(doc) == null) {
        flagInvoice(doc['id'], 'Invoice total or tax details are missing.');
      }
    }
    var direct = 0;
    var expenseReadable = true;
    final seen = <String>{};
    for (final row in expenses) {
      if (!(row['job_id'] == id ||
          (row['job_id'] == null && ids.contains(row['document_id'])))) {
        continue;
      }
      final key = (row['allocation_id'] ?? row['id'])?.toString() ?? '';
      if (key.isEmpty ||
          !seen.add(key) ||
          row['payroll_operation_id'] != null ||
          row['direction'] == 'income') {
        continue;
      }
      final value = row['amount_minor'] is int
          ? row['amount_minor'] as int
          : reportCents(row['amount']);
      if (value == null || value < 0) {
        expenseReadable = false;
        flagInvoice(row['document_id'], 'A linked expense amount needs review.');
      } else {
        direct += value;
      }
    }
    if (readIssues.contains('Job expenses could not be read.')) {
      expenseReadable = false;
    }
    if (!expenseReadable) issues.add('Some job expenses are unreadable.');
    final credits = _laborByJob[id] ?? const [];
    final ownerByAllocation = <String, int>{};
    final ownerByLine = <(Object?, String), int>{};
    if (estimateHistoricalLabor && !projected &&
        (ownerLaborEstimates.isNotEmpty || ownerLaborProfile != null)) {
      for (final doc in docs) {
        final invoiceId = doc['id'].toString();
        final profile = ownerLaborProfile;
        final auto = profile != null && _isNewOwnerLaborInvoice(doc, profile)
            ? {for (final match in _matchedOwnerLabor(doc)) match.lineId: match.estimate}
            : const <String, OwnerLaborEstimate>{};
        for (final option in ownerLaborOptions(doc)) {
          final estimate = ownerLaborEstimates[(invoiceId, option.lineId)] ?? auto[option.lineId];
          if (estimate == null || estimate.minutes <= 0 ||
              estimate.allocationId != option.allocationId) {
            continue;
          }
          final cost = (estimate.minutes * ownerLaborRateCents / 60).round();
          final allocation = option.allocationId;
          if (allocation == null) {
            ownerByLine[(doc['id'], option.lineId)] = cost;
          } else {
            ownerByAllocation[allocation] = cost;
          }
        }
      }
    }
    var laborTotal = 0, laborKnown = true, estimatedLabor = false;
    final seenCredits = <String>{};
    for (final r in credits) {
      if (!seenCredits.add((r['allocation_id'] ?? r['id']).toString())) {
        continue;
      }
      final ownerCost = ownerByAllocation[r['allocation_id']?.toString()];
      if (ownerCost != null) {
        laborTotal += ownerCost;
        estimatedLabor = true;
        continue;
      }
      final paid = reportInt(r['paid_cents']),
          paidMinutes = reportInt(r['paid_minutes']);
      final active =
          r['source_active'] != 0 && r['duplicate_of_task_id'] == null;
      if (r['duplicate_of_task_id'] != null && paidMinutes > 0) {
        laborKnown = false;
        flagInvoice(r['invoice_id'], 'Paid labor may be duplicated.');
        continue;
      }
      if (!active && paidMinutes == 0) {
        if (r['duplicate_of_task_id'] == null &&
            r['completed'] == 1 &&
            reportInt(r['actual_minutes']) > 0) {
          laborKnown = false;
          flagInvoice(r['invoice_id'], 'A completed labor assignment is inactive.');
        }
        continue;
      }
      final actual = reportInt(r['actual_minutes']);
      final expected = projected
          ? math.max(actual, reportInt(r['estimated_minutes']))
          : actual;
      final minutes = active && (projected || r['completed'] == 1)
          ? expected
          : paidMinutes;
      final remaining = minutes - paidMinutes;
      final assignmentRate = reportInt(r['rate_cents']);
      final rate = assignmentRate > 0
          ? assignmentRate : reportInt(r['saved_employee_rate_cents']);
      if (remaining < 0 ||
          (r['paid_operation_id'] != null && paidMinutes == 0) ||
          (r['owner_prior_paid'] == 1 && paidMinutes < minutes) ||
          (remaining > 0 && rate <= 0)) {
        laborKnown = false;
        flagInvoice(r['invoice_id'], r['owner_prior_paid'] == 1 && paidMinutes < minutes
            ? 'The original historical payroll cost is unavailable.'
            : remaining > 0 && rate <= 0
                ? 'An assigned mechanic rate is missing.'
                : 'Saved labor payment or hours need review.');
      } else {
        laborTotal += paid + (remaining * rate / 60).round();
      }
    }
    final hasUnlinkedCredits = credits.any((r) =>
      r['invoice_id'] == null || (r['source_line_id'] ?? r['labor_line_id']) == null);
    for (final doc in docs) {
      if (doc['lines'] is! List) {
        laborKnown = false;
        flagInvoice(doc['id'], 'Invoice item details are unavailable.');
        continue;
      }
      for (final line in (doc['lines'] as List).whereType<Map>().where(
        isInvoiceLaborLine,
      )) {
        final linked = credits.where((r) =>
          line['id'] != null && r['invoice_id'] == doc['id'] &&
            (r['source_line_id'] ?? r['labor_line_id']) == line['id']);
        if (linked.any((r) => r['source_active'] != 0 &&
            r['duplicate_of_task_id'] == null)) {
          continue;
        }
        final ownerCost = ownerByLine[(doc['id'], line['id'].toString())];
        if (ownerCost != null) {
          laborTotal += ownerCost;
          estimatedLabor = true;
          continue;
        }
        final hours = reportNumber(line['quantity']);
        final invoiceDate = dateOf(doc['document_date']);
        if (estimateHistoricalLabor && !projected &&
            invoiceDate != null && invoiceDate.year == _historicalLaborYear &&
            invoiceDate.isBefore(DateTime.parse(invoicePayrollCutover)) &&
            !hasUnlinkedCredits && linked.isEmpty &&
            (line['id'] != null || credits.isEmpty) &&
            reportCents(line['unit_price']) == _historicalLaborBillingRate &&
            hours.isFinite && hours > 0 &&
            (hours * _historicalLaborCostRate).isFinite) {
          laborTotal += (hours * _historicalLaborCostRate).round();
          estimatedLabor = true;
          continue;
        }
        laborKnown = false;
        flagInvoice(doc['id'], 'A labor line has no active mechanic assignment.');
      }
    }
    if (!laborKnown) {
      issues.add('Mechanic hours, rates or original paid costs need review.');
    }
    return ReportJobFigure(
      job: job,
      sales: sales,
      expenses: expenseReadable ? direct : null,
      labor: laborKnown ? laborTotal : null,
      issues: issues,
      invoices: docs,
      invoiceIssues: invoiceIssues,
      estimatedLabor: estimatedLabor,
    );
  }

  ReportJobProfitability jobProfitability(ReportPeriod period) {
    final invoicedJobs = <String, List<ReportRow>>{};
    final jobsOutsidePeriod = <String>{};
    for (final invoice in invoices) {
      final jobId = invoice['job_id']?.toString();
      if (jobId == null || jobId.isEmpty) continue;
      if (inPeriod(period, invoice['document_date'])) {
        (invoicedJobs[jobId] ??= []).add(invoice);
      } else {
        jobsOutsidePeriod.add(jobId);
      }
    }

    var included = 0, sales = 0, profit = 0, estimated = 0;
    final jobsById = {for (final job in jobs) job['id'].toString(): job};
    final excluded = <ReportJobProfitExclusion>[];
    for (final MapEntry(key: id, value: selected) in invoicedJobs.entries) {
      final job = jobsById[id];
      if (job == null || jobsOutsidePeriod.contains(id)) {
        excluded.add((job: job, invoices: selected, invoiceIssues: const {},
          reasons: [
            if (job == null) 'The linked job record is unavailable.',
            if (jobsOutsidePeriod.contains(id))
              'Another invoice for this job is outside the date range or undated.',
          ]));
        continue;
      }
      final figure = jobFigure(job, projected: false, estimateHistoricalLabor: true);
      final jobProfit = figure.profit;
      if (jobProfit == null) {
        excluded.add((job: job, invoices: figure.invoices, reasons: figure.issues,
          invoiceIssues: figure.invoiceIssues));
        continue;
      }
      included++;
      if (figure.estimatedLabor) estimated++;
      sales += figure.sales!;
      profit += jobProfit;
    }
    return ReportJobProfitability(
      invoicedJobs: invoicedJobs.length,
      includedJobs: included,
      sales: sales,
      profit: profit,
      excludedJobs: excluded,
      estimatedJobs: estimated,
    );
  }

  ({DateTime start, DateTime end, List<CustomerReportRow> rows})? _customerReport;

  List<CustomerReportRow> customers(ReportPeriod p) {
    final cached = _customerReport;
    if (cached != null && cached.start == p.start && cached.end == p.end) {
      return cached.rows;
    }
    final rows = _buildCustomerReport(p);
    _customerReport = (start: p.start, end: p.end, rows: rows);
    return rows;
  }

  List<CustomerReportRow> _buildCustomerReport(ReportPeriod p) {
    final groups = <String, CustomerReportRow>{};
    for (final doc in invoicesIn(p)) {
      final id = doc['customer_id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final group = groups.putIfAbsent(
        id,
        () => CustomerReportRow(
          id,
          doc['customer_name']?.toString() ?? 'Customer',
        ),
      );
      group.documents.add(doc);
      group.invoices++;
      final net = salesOf(doc);
      if (net != null) {
        group.sales += net;
      } else {
        group.salesKnown = false;
      }
      if (doc['_balance_known'] == false) group.balanceKnown = false;
      final gross = reportCents(doc['total_amount']);
      final received = reportInt(doc['_received_cents']);
      if (gross != null) {
        group.balance += math.max(0, gross - received);
      } else {
        group.balanceKnown = false;
      }
      if (doc['job_id'] != null) group.jobs.add(doc['job_id'].toString());
    }
    for (final group in groups.values) {
      final earlier = invoices.any(
        (r) =>
            r['customer_id'] == group.id &&
            (reportDate(r['document_date'])?.isBefore(p.start) ?? false),
      );
      group.newCustomer = !earlier;
      for (final id in group.jobs) {
        final job = jobs.where((r) => r['id'] == id).firstOrNull;
        final all = invoices
            .where((r) => r['job_id'] == id)
            .map((r) => r['id'])
            .toSet();
        final selected = group.documents
            .where((r) => r['job_id'] == id)
            .map((r) => r['id'])
            .toSet();
        if (job == null || all.difference(selected).isNotEmpty) {
          group.profit = null;
          break;
        }
        final figure = jobFigure(job, projected: false);
        if (figure.profit == null) {
          group.profit = null;
          break;
        }
        group.profit = group.profit! + figure.profit!;
      }
      if (group.documents.any(
        (r) => salesOf(r) == null || r['job_id'] == null,
      )) {
        group.profit = null;
      }
    }
    return groups.values.toList()..sort((a, b) => b.sales.compareTo(a.sales));
  }

  late final _itemCosts = _indexItemCosts();

  ({
    Map<_InvoiceItemKey, List<ReportRow>> expenses,
    Map<(Object?, Object?), List<ReportRow>> labor,
    Map<Object, Object> jobsByInvoice,
    Map<Object, List<ReportRow>> unassignedByInvoice,
    Map<Object, List<ReportRow>> unassignedByJob,
  }) _indexItemCosts() {
    final linesByInvoice = <_InvoiceItemKey, List<Object>>{};
    final linesByJob = <(Object?, Object?), List<Object>>{};
    final jobsByInvoice = <Object, Object>{};
    final itemDescriptions = <_PurchaseDescriptionKey, Set<_InvoiceItemKey>>{};
    final itemQuantities = <_InvoiceItemKey, double>{};
    final savedUnitCosts = <_InvoiceItemKey>{};
    for (final invoice in invoices) {
      final invoiceId = invoice['id'] as Object;
      final Object? jobId = invoice['job_id'];
      if (jobId != null) jobsByInvoice[invoiceId] = jobId;
      for (final line in (invoice['lines'] as List? ?? const []).whereType<Map>()) {
        final Object? lineId = line['id'];
        if (lineId == null || isInvoiceLaborLine(line) || line['line_kind'] == 'discount') {
          continue;
        }
        final key = (invoiceId, lineId);
        (linesByInvoice[key] ??= []).add(invoiceId);
        if (jobId != null) {
          (linesByJob[(jobId, lineId)] ??= []).add(invoiceId);
        }
        final quantity = reportNumber(line['quantity']);
        if (!quantity.isFinite || quantity <= 0) continue;
        itemQuantities[key] = quantity;
        if (reportCents(line['unit_cost'] ?? line['cost_price']) != null) {
          savedUnitCosts.add(key);
        }
        for (final raw in {line['name'], line['description']}) {
          final label = _purchaseDescription(raw);
          if (label.isEmpty) continue;
          (itemDescriptions[(true, invoiceId, label)] ??= {}).add(key);
          if (jobId != null) {
            (itemDescriptions[(false, jobId, label)] ??= {}).add(key);
          }
        }
      }
    }

    final expensesByLine = <_InvoiceItemKey, List<ReportRow>>{};
    final laborByLine = <(Object?, Object?), List<ReportRow>>{};
    final unassignedByInvoice = <Object, List<ReportRow>>{};
    final unassignedByJob = <Object, List<ReportRow>>{};
    final unassigned = <ReportRow>[];
    final allocationsPerExpense = <String, int>{};
    for (final row in expenses) {
      final transactionId = (row['transaction_id'] ?? row['id'])?.toString();
      if (transactionId != null) {
        allocationsPerExpense.update(transactionId, (count) => count + 1, ifAbsent: () => 1);
      }
      if (row['direction'] == 'income' || row['payroll_operation_id'] != null) {
        continue;
      }
      final invoiceId = row['document_id'];
      final jobId = row['job_id'];
      final matches = <(Object, Object)>{};
      var ambiguous = false;
      // Explicit line references on older allocations can be scoped to a job
      // instead of an invoice. Use them only if they identify a unique line.
      for (final lineId in {row['source_line_id'], row['sales_document_line_id']}) {
        if (lineId == null) continue;
        final candidates = invoiceId != null
            ? linesByInvoice[(invoiceId, lineId)]
            : linesByJob[(jobId, lineId)];
        if (candidates == null) continue;
        if (candidates.length > 1) {
          ambiguous = true;
          break;
        }
        matches.add((candidates.single, lineId));
      }
      if (matches.singleOrNull case final line? when !ambiguous) {
        (expensesByLine[line] ??= []).add(row);
      } else {
        unassigned.add(row);
      }
    }

    final savedTransactions = {for (final row in transactions) row['id']?.toString(): row};
    final receiptMatches = <_ReceiptItemMatch>[];
    final receiptsPerLine = <_InvoiceItemKey, int>{};
    final unavailableLines = {
      ...savedUnitCosts,
      ...expensesByLine.keys,
      for (final entry in linesByInvoice.entries)
        if (entry.value.length != 1) entry.key,
    };
    for (final row in unassigned) {
      final id = (row['transaction_id'] ?? row['id'])?.toString();
      if (id == null || allocationsPerExpense[id] != 1) continue;
      final invoiceId = row['document_id'], jobId = row['job_id'];
      if (invoiceId != null && jobId != null && jobsByInvoice[invoiceId] != jobId) {
        continue;
      }
      final match = _matchReceiptItems(
        row,
        savedTransactions[id] ?? row,
        descriptions: itemDescriptions,
        quantities: itemQuantities,
        unavailableLines: unavailableLines,
      );
      if (match == null) continue;
      receiptMatches.add((expense: row, costs: match));
      for (final line in match.keys) {
        receiptsPerLine.update(line, (count) => count + 1, ifAbsent: () => 1);
      }
    }
    final matchedExpenses = <ReportRow>{};
    for (final match in receiptMatches) {
      if (match.costs.keys.any((line) => receiptsPerLine[line] != 1)) continue;
      matchedExpenses.add(match.expense);
      for (final entry in match.costs.entries) {
        expensesByLine[entry.key] = [
          {'amount_minor': entry.value, '_report_matched_receipt': true},
        ];
      }
    }
    for (final row in unassigned) {
      if (matchedExpenses.contains(row)) continue;
      if (row['document_id'] case final Object invoiceId) {
        (unassignedByInvoice[invoiceId] ??= []).add(row);
      } else if (row['job_id'] case final Object jobId) {
        (unassignedByJob[jobId] ??= []).add(row);
      }
    }

    for (final row in labor) {
      final invoiceId = row['invoice_id'];
      final lineId = row['source_line_id'] ?? row['labor_line_id'];
      if (invoiceId != null && lineId != null) {
        (laborByLine[(invoiceId, lineId)] ??= []).add(row);
      }
    }
    return (
      expenses: expensesByLine,
      labor: laborByLine,
      jobsByInvoice: jobsByInvoice,
      unassignedByInvoice: unassignedByInvoice,
      unassignedByJob: unassignedByJob,
    );
  }

  static String _purchaseDescription(Object? raw) =>
      raw is String
          ? raw.toLowerCase().replaceAll(RegExp(r'[\s‐-―_-]+'), ' ').trim()
          : '';

  static Map<_InvoiceItemKey, int>? _matchReceiptItems(
    ReportRow allocation,
    ReportRow savedTransaction, {
    required Map<_PurchaseDescriptionKey, Set<_InvoiceItemKey>> descriptions,
    required Map<_InvoiceItemKey, double> quantities,
    required Set<_InvoiceItemKey> unavailableLines,
  }) {
    // An explicit line reference takes precedence, even when it needs review.
    if (allocation['source_line_id'] != null || allocation['sales_document_line_id'] != null) {
      return null;
    }
    final invoiceId = allocation['document_id'];
    final Object? scope = invoiceId ?? allocation['job_id'];
    final total = _expenseAmount(allocation);
    final extraction = savedTransaction['receipt_extraction'] ?? allocation['receipt_extraction'];
    if (scope == null ||
        total == null ||
        total <= 0 ||
        _expenseAmount(savedTransaction) != total ||
        extraction is! Map ||
        extraction['review_confirmed'] != true) {
      return null;
    }
    final receiptItems = extraction['items'];
    if (receiptItems is! List || receiptItems.isEmpty) return null;

    final costs = <_InvoiceItemKey, int>{};
    for (final item in receiptItems) {
      if (item is! Map) return null;
      final label = _purchaseDescription(item['description']);
      final quantity = reportNumber(item['quantity']);
      final unit = num.tryParse('${item['unit_price']}');
      final amount = reportCents(item['total_amount']) ??
          (unit == null ? null : reportCents(unit * quantity));
      final candidates = descriptions[(invoiceId != null, scope, label)];
      if (candidates == null || amount == null || amount <= 0 || quantity <= 0) {
        return null;
      }
      final line = candidates.where((key) => quantities[key] == quantity).singleOrNull;
      if (line == null || unavailableLines.contains(line) || costs.containsKey(line)) {
        return null;
      }
      costs[line] = amount;
    }
    return costs.values.fold(0, (sum, cents) => sum + cents) == total ? costs : null;
  }

  static int? _expenseAmount(ReportRow row) =>
      row['amount_minor'] is int ? row['amount_minor'] as int : reportCents(row['amount']);

  ({int count, int? amount}) unassignedItemExpenses(ItemReportRow item) {
    final jobIds = {
      for (final id in item.invoiceIds) ?_itemCosts.jobsByInvoice[id],
    };
    final rows = [
      for (final id in item.invoiceIds) ...?_itemCosts.unassignedByInvoice[id],
      for (final id in jobIds) ...?_itemCosts.unassignedByJob[id],
    ];
    return (count: rows.length, amount: _sum(rows.map(_expenseAmount)));
  }

  ({DateTime start, DateTime end, List<ItemReportRow> rows})? _itemReport;

  List<ItemReportRow> items(ReportPeriod p) {
    final cached = _itemReport;
    if (cached != null && cached.start == p.start && cached.end == p.end) {
      return cached.rows;
    }
    final rows = _buildItemReport(p);
    _itemReport = (start: p.start, end: p.end, rows: rows);
    return rows;
  }

  ({int cents, int incompleteInvoices}) invoicedLaborSales(ReportPeriod period) {
    var cents = 0;
    var incompleteInvoices = 0;
    for (final invoice in invoices) {
      final date = dateOf(invoice['document_date']);
      if (date != null && !period.containsDate(date)) continue;
      final lines = invoice['lines'];
      if (date == null || lines is! List) {
        incompleteInvoices++;
        continue;
      }
      var incomplete = false;
      for (final line in lines) {
        if (line is! Map) {
          incomplete = true;
        } else if (isInvoiceLaborLine(line)) {
          final net = _invoiceLineRevenue(line);
          if (net == null) {
            incomplete = true;
          } else {
            cents += net;
          }
        }
      }
      if (incomplete) incompleteInvoices++;
    }
    return (cents: cents, incompleteInvoices: incompleteInvoices);
  }

  static int? _invoiceLineRevenue(Map line) {
    final quantity = num.tryParse('${line['quantity']}');
    final price = num.tryParse('${line['unit_price']}');
    return reportCents(line['net_amount']) ??
        (quantity == null || price == null ? null : reportCents(quantity * price));
  }

  List<ItemReportRow> _buildItemReport(ReportPeriod p) {
    final groups = <String, ItemReportRow>{};
    for (final doc in invoicesIn(p)) {
      final lines = (doc['lines'] as List? ?? const []).whereType<Map>();
      for (final raw in lines) {
        final line = Map<String, dynamic>.from(raw);
        final name = line['name']?.toString() ?? 'Item';
        final laborLine = isInvoiceLaborLine(line);
        final normalizedName = name.trim().toLowerCase();
        final genericLabor =
            laborLine &&
            (normalizedName == 'labor' || normalizedName == 'labour');
        final id = genericLabor
            ? 'manual:labor:labor'
            : line['item_id']?.toString() ??
                  'manual:${laborLine ? 'labor' : 'item'}:$normalizedName';
        final group = groups.putIfAbsent(
          id,
          () => ItemReportRow(
            id,
            genericLabor ? 'Labor' : name,
            laborLine,
            discount: line['line_kind'] == 'discount',
          ),
        );
        final qty = reportNumber(line['quantity']);
        final revenue = _invoiceLineRevenue(line);
        group.quantity += qty;
        group.revenue += revenue ?? 0;
        group.invoiceIds.add(doc['id'].toString());
        int? cost;
        if (line['line_kind'] == 'discount') {
          cost = 0;
        } else if (!laborLine) {
          final unit = reportCents(line['unit_cost'] ?? line['cost_price']);
          cost = unit == null ? null : (unit * qty).round();
          final allocations = _itemCosts.expenses[(doc['id'], line['id'])];
          if (allocations != null) {
            cost = _sum(allocations.map(_expenseAmount));
            if (allocations.first['_report_matched_receipt'] == true) {
              group.linesMatchedToReceipts++;
            }
          }
        } else {
          final allocations = _itemCosts.labor[(doc['id'], line['id'])] ?? const [];
          final byId = {
            for (final row in allocations)
              (row['allocation_id'] ?? row['id']).toString(): row,
          };
          final parts = byId.values
              .where(
                (r) =>
                    (r['source_active'] != 0 &&
                        r['duplicate_of_task_id'] == null) ||
                    reportInt(r['paid_minutes']) > 0 ||
                    (r['duplicate_of_task_id'] == null &&
                        r['completed'] == 1 &&
                        reportInt(r['actual_minutes']) > 0),
              )
              .toList();
          if (parts.isNotEmpty) {
            cost = _sum(
              parts.map((r) {
                if (r['duplicate_of_task_id'] != null ||
                    (r['source_active'] == 0 &&
                        reportInt(r['paid_minutes']) == 0)) {
                  return null;
                }
                final actual = reportInt(r['actual_minutes']);
                final paidMinutes = reportInt(r['paid_minutes']);
                if (r['completed'] != 1 && (paidMinutes <= 0 || paidMinutes != actual)) {
                  return null;
                }
                final remaining = actual - paidMinutes;
                final rate = reportInt(r['rate_cents']);
                if (remaining < 0 ||
                    (remaining > 0 && rate <= 0) ||
                    (r['paid_operation_id'] != null && paidMinutes == 0)) {
                  return null;
                }
                return reportInt(r['paid_cents']) +
                    (remaining * rate / 60).round();
              }),
            );
          }
          // Historical lines may include an explicit cost from the invoice
          // even when their linked payroll allocations are unavailable.
          final unitCost = num.tryParse('${line['unit_cost'] ?? line['cost_price']}');
          if (cost == null && unitCost != null && unitCost > 0 && qty > 0) {
            cost = reportCents(unitCost * qty);
          }
        }
        group.lineCount++;
        if (cost != null) {
          group.linesWithRecordedCost++;
          group.recordedCost += cost;
          group.revenueWithRecordedCost += revenue ?? 0;
        }
      }
    }
    return groups.values.toList()
      ..sort((a, b) => b.revenue.compareTo(a.revenue));
  }
}
