import 'dart:async';
import 'dart:convert';

import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/core/friday_closeout_schedule.dart';
import 'package:briskers_app/core/owner_report_models.dart';
import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/home_screen.dart';
import 'package:briskers_app/screens/jobs/job_detail_screen.dart';
import 'package:briskers_app/screens/jobs/job_document_screen.dart';
import 'package:briskers_app/screens/payroll/owner_payroll_screen.dart';
import 'package:briskers_app/screens/reports/shop_closeout_screen.dart';
import 'package:briskers_app/services/employee_nickname_store.dart';
import 'package:briskers_app/services/friday_closeout_preferences.dart';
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
      expect(result.invoiceReview.ready.map((row) => row.link?.id), ['paid']);
      expect(
        result.invoiceReview.ready.single.invoiceInfo?.work,
        'Other work on the same invoice · Replace oil filter housing gasket',
      );
      final group = result.laborGroups.single;
      expect(group.employeeId, 'mechanic');
      expect(group.name, 'Mac');
      expect(group.remainingMinutes, 120);
      expect(group.tasks, {'allocation': 'Replace oil filter housing gasket'});
      expect(result.jobs.map((row) => row.link?.id), ['job']);
      expect(
        result.invoiceReview.verify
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
      'shop',
      'owner',
      4000,
      assertOwnerGrant: () {},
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
      final result = await LocalShopCloseout(
        reports,
      ).load('shop', isOwner: true, now: DateTime.utc(2026, 11, 27, 21));
      expect(
        result.verify.where((item) => item.link?.id == 'check-task'),
        isEmpty,
      );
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

  testWidgets('dismiss a zero-hour warning locally and undo at phone width', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    final reports = LocalOwnerReports(database: db);
    await tester.runAsync(() async {
      await _seedCloseout(db);
      await db.customStatement(
        "INSERT INTO regular_payroll_tasks VALUES ('shop','zero','job','zero-line','Diagnosis',0)",
      );
      await db.customStatement(
        "INSERT INTO regular_payroll_portions VALUES ('shop','zero-id','zero','mechanic','Done',0,'2026-11-19')",
      );
      await db.customStatement(
        "INSERT INTO local_mechanic_work_credits_v1 (business_id,allocation_id,job_id,labor_line_id,task_id,employee_id,actual_minutes,rate_cents,completed) VALUES ('shop','zero-id','job','zero-line','zero','mechanic',0,4000,1)",
      );
    });
    Future<void> settle() async {
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 8)),
        );
        await tester.pump(const Duration(milliseconds: 15));
      }
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ShopCloseoutScreen(
            businessId: 'shop',
            isOwner: true,
            reports: reports,
            onBackToDashboard: () {},
          ),
        ),
      ),
    );
    await settle();
    final button = find.text('Dismiss');
    await tester.scrollUntilVisible(button, 150);
    await tester.pump();
    expect(button.hitTestable(), findsOneWidget);
    await tester.tap(button);
    await settle();
    expect(button, findsNothing);
    expect(find.text('Completion date missing.'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await settle();
    expect(button, findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });

  testWidgets(
    'closeout opens employee payroll and exact verification and job records at phone width',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final db = BriskersLocalDatabase(NativeDatabase.memory());
      try {
        await tester.runAsync(() => _seedCloseout(db));

        final observer = _CloseoutRouteObserver();
        final reports = LocalOwnerReports(database: db);
        var wentBack = false;
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [observer],
            home: Scaffold(
              body: ShopCloseoutScreen(
                businessId: 'shop',
                isOwner: true,
                reports: reports,
                onBackToDashboard: () => wentBack = true,
              ),
            ),
          ),
        );
        final ready = find.text('Invoices ready to close');
        for (var i = 0; i < 100 && ready.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 10));
        }
        expect(ready, findsOneWidget);
        expect(find.text('Invoices needing verification'), findsOneWidget);
        expect(find.text('1 task · 2.00 unpaid hrs'), findsOneWidget);
        expect(tester.takeException(), isNull);

        Future<Widget> open(String label) async {
          final row = find.text(label);
          if (row.evaluate().isEmpty) {
            await tester.scrollUntilVisible(row, 160);
          }
          await tester.ensureVisible(row);
          await tester.pump();
          await tester.tap(row);
          final route = observer.lastPushed!;
          final page = route.builder(
            tester.element(find.byType(ShopCloseoutScreen)),
          );
          // Check the target boundary before opening another feature's real screen.
          observer.navigator!.removeRoute(route);
          await tester.pump();
          for (
            var i = 0;
            i < 100 &&
                find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
            i++
          ) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
            await tester.pump(const Duration(milliseconds: 12));
          }
          expect(find.byType(LinearProgressIndicator), findsNothing);
          return page;
        }

        final payroll = await open('Mac') as OwnerPayrollScreen;
        expect(payroll.employeeId, 'mechanic');
        expect(payroll.initialTab, 1);
        expect(payroll.closeoutLabor, {
          'allocation': 'Replace oil filter housing gasket',
        });
        expect(payroll.database, same(db));

        final readyInvoice =
            await open('Invoice #100 · J-1') as JobDocumentScreen;
        expect(readyInvoice.documentId, 'paid');
        expect(readyInvoice.initialTab, 'payment');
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
        await tester.scrollUntilVisible(back, -180);
        await tester.ensureVisible(back);
        await tester.tap(back);
        expect(wentBack, isTrue);
        expect(tester.takeException(), isNull);
      } finally {
        await _disposeWidgetDatabase(tester, db);
      }
    },
  );

  test(
    'a fully covered invoice with an ambiguous ledger match opens payment review',
    () async {
      final db = BriskersLocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final reports = LocalShopCloseout(LocalOwnerReports(database: db));
      final review = await reports.reviewInvoices(
        OwnerReportData(
          business: 'shop',
          invoices: [
            {
              'id': 'reviewed',
              'kind': 'invoice',
              'business_id': 'shop',
              'document_number': '803',
              'display_status_code': 'pending_close',
            },
          ],
          transactions: [
            {
              'id': 'receipt',
              'document_id': 'reviewed',
              'business_id': 'shop',
              'direction': 'income',
              '_report_payment_review': true,
            },
          ],
          jobs: [],
          expenses: [],
          labor: [],
        ),
        isOwner: true,
      );
      expect(review.ready, isEmpty);
      expect(
        review.verify.single.link?.destination,
        CloseoutDestination.paymentReview,
      );
      expect(review.verify.single.link?.id, 'reviewed');
    },
  );

  testWidgets(
    'Friday replaces Home and the regular invoice shortcut uses the same records',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      final db = BriskersLocalDatabase(NativeDatabase.memory());
      debugUseLocalDatabase(db);
      try {
        await tester.runAsync(() => _seedCloseout(db));
        await BriskersConnectionModeController.instance.setMode(
          BriskersConnectionMode.offline,
        );
        await const FridayCloseoutPreferences(
          'shop',
        ).save(const FridayCloseoutSchedule(enabled: true));
        var now = DateTime.utc(2026, 11, 28, 5, 59);
        final reports = LocalOwnerReports(database: db);
        final routeObserver = _CloseoutRouteObserver();
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: HomeScreen(
                businessId: 'shop',
                roleCode: 'owner',
                jobsCount: 0,
                dashboardReports: reports,
                closeoutNow: () => now,
                onCustomersTap: () {},
                onAppointmentsTap: () {},
                onJobsTap: () {},
                onInvoicesTap: () {},
                onMoreTap: () {},
              ),
              bottomNavigationBar: const SizedBox(
                height: 60,
                child: Text('Main dock'),
              ),
            ),
          ),
        );

        Future<void> waitFor(Finder finder) async {
          for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
            await tester.pump(const Duration(milliseconds: 12));
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
          }
          expect(finder, findsOneWidget);
        }

        await waitFor(find.text('Friday Closeout'));
        expect(find.text('Owner Dashboard'), findsNothing);
        expect(find.text('Needs Attention'), findsNothing);
        expect(find.text('Main dock'), findsOneWidget);
        await tester.tap(find.text('Back to Dashboard'));
        await waitFor(find.text('Owner Dashboard'));
        expect(find.text('Needs Attention'), findsOneWidget);
        expect(find.text('Friday Closeout'), findsOneWidget);

        final shortcut = find.text('Invoice Closeout');
        final tile = find
            .ancestor(of: shortcut, matching: find.byType(InkWell))
            .first;
        await waitFor(find.descendant(of: tile, matching: find.text('2')));
        await tester.ensureVisible(shortcut);
        await tester.tap(shortcut);
        final route = routeObserver.lastPushed!;
        final page =
            route.builder(tester.element(find.byType(HomeScreen)))
                as ShopCloseoutScreen;
        expect(page.invoicesOnly, isTrue);
        await waitFor(find.text('Invoice #100 · J-1'));
        expect(find.text('Invoice #101 · J-1'), findsOneWidget);
        expect(find.text('Completed labor awaiting payroll'), findsNothing);
        Navigator.of(tester.element(find.text('Invoice #100 · J-1'))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final homeScroll = find
            .descendant(
              of: find.byType(HomeScreen),
              matching: find.byType(Scrollable),
            )
            .first;
        await waitFor(homeScroll);
        tester.state<ScrollableState>(homeScroll).position.jumpTo(0);
        await waitFor(find.text('Owner Dashboard'));

        await tester.ensureVisible(find.text('Friday Closeout'));
        await tester.tap(find.text('Friday Closeout'));
        await waitFor(find.text('Invoices ready to close'));
        expect(find.text('Owner Dashboard'), findsNothing);
        now = now.add(const Duration(minutes: 2));
        await tester.pump(const Duration(minutes: 2));
        expect(find.text('Owner Dashboard'), findsOneWidget);
        expect(find.text('Friday Closeout'), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await _disposeWidgetDatabase(tester, db);
        debugUseLocalDatabase(null);
      }
    },
  );
}

Future<void> _disposeWidgetDatabase(
  WidgetTester tester,
  BriskersLocalDatabase db,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  var closed = false;
  unawaited(db.close().then((_) => closed = true));
  for (var i = 0; i < 100 && !closed; i++) {
    await tester.pump(const Duration(milliseconds: 12));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  expect(
    closed,
    isTrue,
    reason: 'Drain local reads before ending the widget test.',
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
