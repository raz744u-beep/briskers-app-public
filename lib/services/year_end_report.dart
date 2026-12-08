import '../core/owner_report_models.dart';
import 'local_employee_reports.dart';
import 'local_financial_cache.dart';
import 'local_owner_reports.dart';

class YearEndPay {
  const YearEndPay(this.employee);
  final EmployeeReportRow employee;

  String get name => employee.name;
  List<EmployeeReportPayment> get payments => employee.payments;
  int get paidCents => employee.paidCents;
  List<String> issues({required bool worksheet}) {
    final seen = <(DateTime?, int?)>{};
    final possibleDuplicate = payments
        .where((row) => row.cents != null && row.cents! > 0)
        .any((row) => !seen.add((row.date, row.cents)));
    return [
      if (possibleDuplicate) 'Same-date, same-amount payments need review.',
      if (worksheet && payments.any((row) => row.grossCents == null))
        'Expense-only payments have no saved gross breakdown.',
      if (worksheet && payments.any((row) => row.method.isEmpty))
        'Some payments have no saved payment method.',
    ];
  }

  int get postedGrossCents =>
      payments.fold(0, (total, row) => total + (row.grossCents ?? 0));
  int get expenseOnlyCents => payments
      .where((row) => row.grossCents == null)
      .fold(0, (total, row) => total + (row.cents ?? 0));
}

typedef YearEndExpense = ({
  DateTime date,
  String payee,
  String method,
  int? cents,
});

class YearEndExpenseCategory {
  YearEndExpenseCategory(this.name);
  final String name;
  final rows = <YearEndExpense>[];
  int get recordedCents =>
      rows.fold(0, (total, row) => total + (row.cents ?? 0));
}

class YearEndReport {
  YearEndReport({
    required this.period,
    required OwnerReportData financial,
    required EmployeeReportData payroll,
    Map<String, String> categoryNames = const {},
  }) : people = [
         for (final employee in payroll.employees)
           if (!employee.historical) YearEndPay(employee),
       ] {
    if (period.start.year == 2026) {
      final sales = financial.invoicedLaborSales(period);
      final mechanics = payroll.employees.where(
        (row) => row.isMechanic == true,
      );
      final mechanicPay = mechanics.fold<int>(
        0,
        (total, row) => row.payments.fold(
          total,
          (sum, pay) => sum + (pay.grossCents ?? pay.cents ?? 0),
        ),
      );
      final unidentified = payroll.employees
          .where((row) => row.isMechanic == null)
          .fold<int>(0, (total, row) => total + row.payments.length);
      final review = [
        if (sales.incompleteInvoices > 0)
          '${sales.incompleteInvoices} invoices could not be checked for labor sales.',
        if (unidentified > 0)
          '$unidentified payroll entries are for people whose role could not be verified.',
        if (payroll.review.isNotEmpty)
          'Some payroll entries need review in Reports → Employees.',
        if (mechanics.any(
          (row) => YearEndPay(row).issues(worksheet: false).isNotEmpty,
        ))
          'Some mechanic payments have the same date and amount. Check for duplicates.',
      ];
      labor = (
        salesCents: sales.cents,
        payrollCents: mechanics.isEmpty ? null : mechanicPay,
        profitCents: mechanics.isEmpty || sales.incompleteInvoices > 0
            ? null
            : sales.cents - mechanicPay,
        issues: review,
      );
    } else {
      labor = null;
    }
    final categories = <String, YearEndExpenseCategory>{};
    var undated = 0;
    var missingAmounts = 0;
    var uncategorized = 0;
    for (final row in financial.transactions) {
      if (row['direction'] != 'expense') continue;
      final date = reportDate(row['transaction_date']);
      if (date == null) {
        undated++;
        continue;
      }
      if (!period.containsDate(date)) continue;
      final category =
          _text(row['category']) ??
          _text(row['category_name']) ??
          categoryNames[row['category_id']];
      if (category == null) uncategorized++;
      final label = category ?? 'Uncategorized';
      final group = categories.putIfAbsent(
        _normalized(label),
        () => YearEndExpenseCategory(label),
      );
      final cents = reportCents(row['amount']);
      if (cents == null) missingAmounts++;
      group.rows.add((
        date: date,
        payee:
            _text(row['counterparty']) ??
            _text(row['counterparty_name']) ??
            _text(row['payee_text']) ??
            'Payee unavailable',
        method:
            _text(row['payment_method_name']) ??
            _text(row['payment_method']) ??
            '',
        cents: cents,
      ));
    }
    expenseCategories = categories.values.toList()
      ..sort((a, b) => _normalized(a.name).compareTo(_normalized(b.name)));
    for (final group in expenseCategories) {
      group.rows.sort((a, b) {
        final byDate = a.date.compareTo(b.date);
        return byDate != 0 ? byDate : a.payee.compareTo(b.payee);
      });
    }
    issues = [
      if (financial.readIssues.contains(
        'Saved financial records could not be read.',
      ))
        'Some saved financial records could not be read. Expense totals may be incomplete.',
      if (undated > 0)
        '$undated expense records have no usable date and could not be assigned to a year.',
      if (missingAmounts > 0)
        '$missingAmounts expenses in this period have no usable amount.',
      if (uncategorized > 0)
        '$uncategorized expenses in this period are uncategorized.',
      if (payroll.review.isNotEmpty)
        '${payroll.review.length} payroll records need review in Reports → Employees.',
      if (payroll.employees.any(
        (row) => row.historical && row.payments.isNotEmpty,
      ))
        'Unlinked historical payroll names may affect these totals. Review name mappings in Reports → Employees.',
    ];
  }

  final ReportPeriod period;
  final List<YearEndPay> people;
  late final ({
    int salesCents,
    int? payrollCents,
    int? profitCents,
    List<String> issues,
  })?
  labor;
  late final List<YearEndExpenseCategory> expenseCategories;
  late final List<String> issues;

  int get recordedExpenseCents =>
      expenseCategories.fold(0, (total, group) => total + group.recordedCents);
  int get year => period.start.year;
  bool get isYearToDate => period.end != DateTime(year, 12, 31);

  static ReportPeriod calendarYear(int year, DateTime today) => ReportPeriod(
    DateTime(year),
    year == today.year ? ReportPeriod.day(today) : DateTime(year, 12, 31),
  );

  static Future<YearEndReport> load(
    LocalOwnerReports repository,
    String business,
    ReportPeriod period, {
    required bool isOwner,
  }) async {
    if (!isOwner || business.trim().isEmpty) {
      throw StateError('Owner access is required.');
    }
    return repository.db.transaction(() async {
      final financial = await repository.load(business, isOwner: isOwner);
      final payroll = await LocalEmployeeReports(
        database: repository.db,
      ).load(business, period, isOwner: isOwner);
      final options = await LocalFinancialCache(
        database: repository.db,
      ).loadOptions(business);
      return YearEndReport(
        period: period,
        financial: financial,
        payroll: payroll,
        categoryNames: {
          for (final option
              in (options['categories'] as List? ?? []).whereType<Map>())
            ?_text(option['id']):
                ?(_text(option['name']) ?? _text(option['label'])),
        },
      );
    });
  }

  Iterable<({YearEndPay pay, bool worksheet})> selectedPeople(
    Map<String, bool> selections,
  ) sync* {
    for (final person in people) {
      if (selections[person.employee.id] case final worksheet?) {
        yield (pay: person, worksheet: worksheet);
      }
    }
  }
}

String _normalized(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

String? _text(Object? raw) {
  final value = raw?.toString().trim();
  return value == null || value.isEmpty ? null : value;
}
