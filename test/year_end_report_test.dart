import 'dart:convert';

import 'package:briskers_app/core/briskers_colors.dart';
import 'package:briskers_app/core/owner_report_models.dart';
import 'package:briskers_app/screens/reports/owner_report_panel.dart';
import 'package:briskers_app/local/briskers_local_database.dart'
    show BriskersLocalDatabase;
import 'package:briskers_app/screens/reports/year_end_report_screen.dart';
import 'package:briskers_app/services/local_employee_reports.dart';
import 'package:briskers_app/services/local_financial_cache.dart';
import 'package:briskers_app/services/local_owner_reports.dart';
import 'package:briskers_app/services/year_end_report.dart';
import 'package:briskers_app/services/year_end_report_pdf.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/handoff_qa_fonts.dart';

YearEndReport _report(ReportPeriod period) {
  final chris = EmployeeReportRow(
    'contractor-a',
    'Sample Contractor A',
    position: 'Mechanic',
  );
  chris.payments.addAll([
    (
      date: period.start,
      cents: 32000,
      grossCents: 35000,
      method: 'Zelle',
      savedName: 'Sample Contractor A',
      operationId: 'payroll-operation',
      expense: null,
    ),
    (
      date: period.start,
      cents: 10000,
      grossCents: null,
      method: 'Cash',
      savedName: 'Legacy Alias',
      operationId: null,
      expense: {'id': 'old-payroll-expense'},
    ),
  ]);
  return YearEndReport(
    period: period,
    payroll: (
      employees: [
        EmployeeReportRow('employee', 'Sample Employee'),
        chris,
        EmployeeReportRow('contractor-b', 'Sample Contractor B'),
        EmployeeReportRow('contractor-c', 'Sample Contractor C'),
      ],
      review: [],
      years: [period.start.year],
      employeeNames: {},
      payrollNames: [],
    ),
    financial: OwnerReportData(
      business: 'shop',
      invoices: [
        {
          'id': 'invoice',
          'kind': 'invoice',
          'document_date': '${period.start.year}-01-01',
          'lines': [
            {'name': 'Labor', 'net_amount': 1200},
            {'name': 'Water pump', 'net_amount': 300},
          ],
        },
      ],
      jobs: [],
      expenses: [],
      labor: [],
      transactions: [
        {
          'id': 'parts-1',
          'direction': 'expense',
          'transaction_date': '${period.start.year}-01-01',
          'amount': 100,
          'category': 'Parts',
        },
        {
          'id': 'parts-2',
          'direction': 'expense',
          'transaction_date': '${period.start.year}-01-01',
          'amount': 20,
          'category_id': 'parts',
        },
        {
          'id': 'uncategorized',
          'direction': 'expense',
          'transaction_date': '${period.start.year}-01-01',
          'amount': 15,
        },
        {
          'id': 'unreadable',
          'direction': 'expense',
          'transaction_date': '${period.start.year}-01-01',
          'category': 'Fuel',
        },
        {
          'id': 'excluded',
          'direction': 'expense',
          'transaction_date': '${period.start.year}-01-01',
          'amount': 600,
          'status': 'voided',
        },
        {
          'id': 'future',
          'direction': 'expense',
          'transaction_date': '${period.start.year + 1}-01-01',
          'amount': 50,
        },
        {'id': 'undated', 'direction': 'expense', 'amount': 300},
        {
          'id': 'income',
          'direction': 'income',
          'transaction_date': '${period.start.year}-01-01',
          'amount': 400,
        },
        {
          'id': 'other-shop',
          'business_id': 'other',
          'direction': 'expense',
          'transaction_date': '${period.start.year}-01-01',
          'amount': 200,
        },
      ],
    ),
    categoryNames: {'parts': 'parts'},
  );
}

const _selections = {
  'employee': false,
  'contractor-a': true,
  'contractor-b': true,
  'contractor-c': true,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'uses payments by person and reconciles recorded expenses by category',
    () {
      final today = DateTime(2026, 12, 6);
      final report = _report(YearEndReport.calendarYear(2026, today));
      expect(report.period.end, today);
      expect(report.isYearToDate, isTrue);
      expect(report.labor?.salesCents, 120000);
      expect(report.labor?.payrollCents, 45000);
      expect(report.labor?.profitCents, 75000);
      expect(
        YearEndReport.calendarYear(2025, today).end,
        DateTime(2025, 12, 31),
      );

      final people = report.selectedPeople(_selections).toList();
      expect(people.first.pay.name, 'Sample Employee');
      expect(people.first.pay.paidCents, 0);
      final contractors = people
          .where((row) => row.worksheet)
          .map((row) => row.pay)
          .toList();
      expect(contractors.map((row) => row.name), [
        'Sample Contractor A',
        'Sample Contractor B',
        'Sample Contractor C',
      ]);
      expect(contractors.first.paidCents, 42000);
      expect(contractors.first.postedGrossCents, 35000);
      expect(contractors.first.expenseOnlyCents, 10000);

      expect(report.expenseCategories.map((group) => group.name), [
        'Fuel',
        'Parts',
        'Uncategorized',
      ]);
      expect(report.expenseCategories[1].rows, hasLength(2));
      expect(report.recordedExpenseCents, 13500);
      expect(report.issues, hasLength(3));
    },
  );

  test(
    'loads the owner report from local payroll and expense records',
    () async {
      SharedPreferences.setMockInitialValues({
        'briskers_job_employees_shop': jsonEncode([
          {
            'id': 'contractor-a',
            'name': 'Sample Contractor A',
            'nickname': 'Sample',
          },
        ]),
      });
      final db = BriskersLocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final cache = LocalFinancialCache(database: db);
      await cache.saveOptions('shop', {
        'categories': [
          {'id': 'wages', 'name': 'Payroll'},
        ],
      });
      await cache.saveTransactions('shop', [
        {
          'id': 'older-payroll-expense',
          'direction': 'expense',
          'category_id': 'wages',
          'counterparty': 'Sample',
          'transaction_date': '2025-12-31',
          'amount': 175.25,
        },
      ]);
      final repository = LocalOwnerReports(database: db);
      final period = YearEndReport.calendarYear(2025, DateTime(2026));
      await expectLater(
        YearEndReport.load(repository, 'shop', period, isOwner: false),
        throwsStateError,
      );
      final report = await YearEndReport.load(
        repository,
        'shop',
        period,
        isOwner: true,
      );
      expect(report.people.single.expenseOnlyCents, 17525);
      expect(report.expenseCategories.single.name, 'Payroll');
      expect(report.recordedExpenseCents, 17525);
    },
  );

  test('produces a multipage accountant PDF from a saved snapshot', () async {
    final report = _report(YearEndReport.calendarYear(2025, DateTime(2026)));
    final bytes = await YearEndReportPdf.build(report, _selections);
    final pdf = latin1.decode(bytes);
    expect(pdf, startsWith('%PDF-'));
    expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf), hasLength(5));
    expect(pdf, contains('Briskers 2025 Year-End Report'));
  });

  testWidgets('shows the report and year picker at 360px phone width', (
    tester,
  ) async {
    await tester.runAsync(loadHandoffFonts);
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final years = <int>[];

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: YearEndReportScreen(
          businessId: 'shop',
          isOwner: true,
          repository: LocalOwnerReports(database: db),
          loadReport: (_, _, period, {required isOwner}) async {
            expect(isOwner, isTrue);
            years.add(period.start.year);
            return _report(period);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final header = tester.renderObject<RenderParagraph>(
      find.text('Year-End Reports'),
    );
    expect(header.didExceedMaxLines, isFalse);
    expect(find.text('Share accountant PDF'), findsOneWidget);
    expect(find.text('Yearly payments'), findsOneWidget);
    if (years.first == 2026) {
      expect(find.text('2026 labor profit'), findsOneWidget);
      expect(find.text('Recorded mechanic payroll'), findsOneWidget);
      expect(find.text(r'$750.00'), findsOneWidget);
    }
    final paymentIcon = tester.widget<Icon>(
      find.byIcon(Icons.payments_outlined),
    );
    expect(paymentIcon.color, BriskersColors.tabGreen);
    expect(find.byType(OwnerReportPanel), findsAtLeastNWidgets(2));
    await tester.scrollUntilVisible(
      find.text('Total recorded expenses'),
      200,
      scrollable: find.byType(Scrollable),
    );
    final expenseIcon = tester.widget<Icon>(
      find.byIcon(Icons.receipt_long_outlined),
    );
    expect(expenseIcon.color, BriskersColors.expenses);
    expect(find.text('1 transaction'), findsWidgets);
    expect(find.text('1 transactions'), findsNothing);
    await tester.ensureVisible(find.text('Choose people'));
    await tester.tap(find.text('Choose people'));
    await tester.pumpAndSettle();
    expect(find.text('Sample Employee'), findsOneWidget);
    await tester.tap(find.text('Omit').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Payment total').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Sample Employee'), findsOneWidget);
    await tester.ensureVisible(find.textContaining('Report year ·'));

    await tester.tap(find.textContaining('Report year ·'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('${years.first - 1}'));
    await tester.pumpAndSettle();
    final today = DateTime.now();
    final defaultYear = today.month == DateTime.january
        ? today.year - 1
        : today.year;
    expect(years, [defaultYear, defaultYear - 1]);
    expect(find.textContaining('Year to date'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
