import 'dart:convert';

import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/screens/jobs/job_detail_screen.dart';
import 'package:briskers_app/screens/jobs/job_document_screen.dart';
import 'package:briskers_app/screens/payroll/owner_payroll_screen.dart';
import 'package:briskers_app/screens/reports/shop_closeout_screen.dart';
import 'package:briskers_app/services/employee_nickname_store.dart';
import 'package:briskers_app/services/local_owner_reports.dart';
import 'package:briskers_app/services/local_payroll_repository.dart';
import 'package:briskers_app/services/local_shop_closeout.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'closeout shows remaining labor, verified invoices and active jobs without changing records',
    () async {
      final db = BriskersLocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final reports = LocalOwnerReports(database: db);
      final agenda = LocalShopCloseout(reports);
      final now = DateTime.utc(2026, 11, 27, 21);
      await _seedCloseout(db);
      final before = await reports.revision();

      await expectLater(
        agenda.load('shop', isOwner: false, now: now),
        throwsStateError,
      );
      final result = await agenda.load('shop', isOwner: true, now: now);
      expect(result.friday, DateTime(2026, 11, 27));
      expect(
        result.labor,
        hasLength(1),
        reason: result.verify.map((row) => row.title).join('\n'),
      );
      expect(
        result.labor.single.title,
        'Mac · J-1 · Replace oil filter housing gasket',
      );
      expect(
        result.labor.single.detail,
        contains('2.00 unpaid hrs · Prior-week carryover'),
      );
      expect(result.invoices.map((row) => row.link?.id), ['paid']);
      expect(result.jobs.map((row) => row.link?.id), ['job']);
      expect(
        result.verify
            .singleWhere((row) => row.title.startsWith('Invoice #101'))
            .link,
        (
          destination: CloseoutDestination.invoice,
          id: 'unverified',
          jobId: null,
        ),
      );
      expect(
        result.verify
            .singleWhere((row) => row.title.contains('Replace drive belt'))
            .link,
        (destination: CloseoutDestination.task, id: 'check-task', jobId: 'job'),
      );
      expect(
        result.verify
            .singleWhere((row) => row.title.contains('Replace drive belt'))
            .detail,
        'Completion date missing.',
      );
      expect(await reports.revision(), before);
    },
  );

  test('linked owner labor appears in neither closeout payroll section', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await _seedCloseout(db);
    final reports = LocalOwnerReports(database: db);
    await reports.saveOwnerLaborProfile(
      'shop', 'owner', 4000, assertOwnerGrant: () {},
    );
    await db.customStatement(
      "INSERT INTO regular_payroll_employees VALUES ('shop','owner','Owner',0,0)",
    );
    await db.customStatement(
      "UPDATE regular_payroll_portions SET employee_id='owner', completed_date='2026-11-27' "
      "WHERE id='check-allocation'",
    );
    await db.customStatement(
      "UPDATE local_mechanic_work_credits_v1 SET employee_id='owner', rate_cents=0 "
      "WHERE allocation_id='check-allocation'",
    );
    for (final rate in [0, 4000]) {
      await db.customStatement(
        "UPDATE local_mechanic_work_credits_v1 SET rate_cents=? "
        "WHERE allocation_id='check-allocation'",
        [rate],
      );
      final before = await reports.revision();
      final result = await LocalShopCloseout(reports).load(
        'shop', isOwner: true, now: DateTime.utc(2026, 11, 27, 21),
      );
      expect(result.verify.where((item) => item.link?.id == 'check-task'), isEmpty);
      expect(result.labor.map((item) => item.link?.id), ['task']);
      expect(result.jobs.map((item) => item.link?.id), ['job']);
      expect(await reports.revision(), before);
    }
  });

  test('uninitialized labor records are flagged for verification', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({});
    final closeout = await LocalShopCloseout(
      LocalOwnerReports(database: db),
    ).load('shop', isOwner: true);
    expect(closeout.payrollAvailable, isFalse);
    expect(
      closeout.verify
          .singleWhere((row) => row.title.startsWith('Saved payroll'))
          .link,
      isNull,
    );
  });

  testWidgets(
    'closeout rows open the exact task, invoice payments, and job at phone width',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final db = BriskersLocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await tester.runAsync(() => _seedCloseout(db));

      final observer = _CloseoutRouteObserver();
      final reports = LocalOwnerReports(database: db);
      var wentBack = false;
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [observer],
          home: Scaffold(
            body: SingleChildScrollView(
              child: ShopCloseoutScreen(
                businessId: 'shop',
                isOwner: true,
                reports: reports,
                onBackToDashboard: () => wentBack = true,
              ),
            ),
          ),
        ),
      );
      final verification = find.text('Needs verification');
      for (var i = 0; i < 100 && verification.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(verification, findsOneWidget);
      expect(find.text('Completion date missing.'), findsOneWidget);
      expect(find.text('In progress'), findsOneWidget);
      expect(tester.takeException(), isNull);

      Future<Widget> open(String label) async {
        final row = find.text(label);
        await tester.ensureVisible(row);
        await tester.tap(row);
        final route = observer.lastPushed!;
        final page = route.builder(
          tester.element(find.byType(ShopCloseoutScreen)),
        );
        // Check the target boundary before opening another feature's real screen.
        observer.navigator!.removeRoute(route);
        await tester.pump();
        return page;
      }

      final task =
          await open('Mac · J-1 · Replace drive belt') as OwnerPayrollScreen;
      expect(task.initialTaskId, 'check-task');
      expect(task.jobId, 'job');
      expect(task.database, same(db));
      final invoice = await open('Invoice #101 · J-1') as JobDocumentScreen;
      expect(invoice.documentId, 'unverified');
      expect(invoice.initialTab, 'payment');
      final job = await open('J-1 · Repair') as JobDetailScreen;
      expect(job.jobId, 'job');

      final back = find.text('Back to Dashboard');
      await tester.ensureVisible(back);
      await tester.tap(back);
      expect(wentBack, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

class _CloseoutRouteObserver extends NavigatorObserver {
  MaterialPageRoute<void>? lastPushed;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null && route is MaterialPageRoute<void>) {
      lastPushed = route;
    }
  }
}

Future<void> _seedCloseout(BriskersLocalDatabase db) async {
  SharedPreferences.setMockInitialValues({
    'briskers_document_detail_shop_paid': jsonEncode({
      'id': 'paid',
      'business_id': 'shop',
      'kind': 'invoice',
      'job_id': 'job',
      'status': 'issued',
      'document_number': '100',
      'total_amount': 100,
      'paid_amount': 100,
      'pending_payment': 0,
      'lines': [
        {
          'id': 'other-line',
          'line_kind': 'labor',
          'description': 'Other work on the same invoice',
        },
        {
          'id': 'line',
          'line_kind': 'labor',
          'description': 'Replace oil filter housing gasket',
        },
      ],
    }),
  });
  await db.customStatement(
    "INSERT INTO local_jobs(id,business_id,access_scope,title,status,job_number) VALUES "
    "('job','shop','owner','Repair','in_progress','J-1'),"
    "('done','shop','owner','Done','completed','J-2'),"
    "('foreign','other','owner','Other shop','open','J-3')",
  );
  await db.customStatement(
    "INSERT INTO local_documents(id,business_id,kind,job_id,total,document_date,status,display_status_code,document_number) VALUES "
    "('paid','shop','invoice','job',100,'2026-11-19','issued','paid','100'),"
    "('unverified','shop','invoice','job',75,'2026-11-19','issued','paid','101'),"
    "('closed','shop','invoice','done',50,'2026-11-19','closed','closed','102')",
  );
  await LocalPayrollRepository(db, business: 'shop', owner: true).prepare();
  await EmployeeNicknameStore(database: db).save('shop', 'mechanic', 'Mac');
  await db.customStatement(
    "INSERT INTO regular_payroll_employees VALUES ('shop','mechanic','Mechanic Name',4000,0)",
  );
  await db.customStatement(
    "INSERT INTO regular_payroll_tasks VALUES ('shop','task','job','line','Replace pip filter housing gasket',180)",
  );
  await db.customStatement(
    "INSERT INTO regular_task_metadata (business_id,task_id,task_name) "
    "VALUES ('shop','task','Replace pip filter housing gasket')",
  );
  await db.customStatement(
    "INSERT INTO regular_payroll_task_sources(business_id,task_id,invoice_id,line_id,source_kind) "
    "VALUES('shop','task','paid','line','invoice')",
  );
  await db.customStatement(
    "INSERT INTO regular_payroll_portions VALUES ('shop','allocation','task','mechanic','Done',0,'2026-11-19')",
  );
  await db.customStatement(
    "INSERT INTO local_mechanic_work_credits_v1 "
    "(business_id,allocation_id,job_id,labor_line_id,task_id,employee_id,actual_minutes,rate_cents,completed) "
    "VALUES ('shop','allocation','job','line','task','mechanic',180,4000,1)",
  );
  await db.customStatement(
    "INSERT INTO regular_payroll_work_coverage VALUES ('shop','allocation','part',60,4000,'{}')",
  );
  await db.customStatement(
    "INSERT INTO regular_payroll_tasks VALUES "
    "('shop','check-task','job','check-line','Replace drive belt',60)",
  );
  await db.customStatement(
    "INSERT INTO regular_payroll_portions VALUES "
    "('shop','check-allocation','check-task','mechanic','Done',0,NULL)",
  );
  await db.customStatement(
    "INSERT INTO local_mechanic_work_credits_v1 "
    "(business_id,allocation_id,job_id,labor_line_id,task_id,employee_id,actual_minutes,rate_cents,completed) "
    "VALUES ('shop','check-allocation','job','check-line','check-task','mechanic',60,4000,1)",
  );
}
