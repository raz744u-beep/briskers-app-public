import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/services/local_document_detail_cache.dart';
import 'package:briskers_app/services/local_owner_authorization.dart';
import 'package:briskers_app/services/local_payroll_repository.dart';
import 'package:briskers_app/services/payroll_lan_identity.dart';
import 'package:briskers_app/services/payroll_owner_lease.dart';
import 'package:briskers_app/services/payroll_owner_ledger.dart';
import 'package:briskers_app/services/payroll_owner_lan.dart';
import 'package:briskers_app/screens/payroll/owner_payroll_screen.dart';
import 'package:briskers_app/screens/payroll/payroll_ui_scope.dart';

class _Unused implements OwnerEnrollmentStore {
  @override Future<String?> read() async => null;
  @override Future<void> write(String value) async {}
  @override Future<void> clear() async {}
}
class _NoInternet extends HttpOverrides {
  @override HttpClient createHttpClient(SecurityContext? context) => throw StateError('Internet must not be used');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final currentHolder in [true, false]) {
    testWidgets('regular employee payroll records or holds payment safely, currentHolder=$currentHolder', (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final mode = BriskersConnectionModeController.instance;
      mode.useSafeOfflineFallback();
      addTearDown(() => mode.setMode(BriskersConnectionMode.auto));
      final previous = HttpOverrides.current;
      HttpOverrides.global = _NoInternet();
      final folder = (await tester.runAsync(() => Directory.systemTemp.createTemp('regular-payroll-ui')))!;
      final file = File('${folder.path}/shop.sqlite');
      var db = BriskersLocalDatabase(NativeDatabase(file));
      final values = <String, String>{};
      final root = await PayrollLanIdentity.fromSeed(List.filled(32, 1));
      final identity = currentHolder ? root : await PayrollLanIdentity.fromSeed(List.filled(32, 2));
      const who = OwnerSessionIdentity('owner', 'regular-app-session');
      var devicePromptCount = 0;
      final auth = LocalOwnerAuthorization(store: _Unused(), currentIdentity: () => who,
        verifyOwner: (_) async => throw StateError('No Supabase required'),
        authenticateDevice: () async { devicePromptCount++; return true; },
        verifyLocalOwner: (shop) async => VerifiedOwnerEnrollment(who, shop));
      Future<LocalOwnerGrant> unlock(String shop) => auth.authorizeSession(shop);
      PayrollOwnerLease lease() => PayrollOwnerLease(identity: identity, business: 'shop', anchor: root.deviceId,
        read: (key) async => values[key], write: (key, value) async { values[key] = value; });
      var authority = lease();
      if (currentHolder) await authority.migrate(await unlock('shop'));
      var network = PayrollOwnerLan(lease: authority, database: db, actor: 'owner', approve: (_) async => null);
      addTearDown(() async {
        await network.close(); await db.close();
        LocalDocumentDetailCache.sqliteWritesEnabled = false;
        HttpOverrides.global = previous; await folder.delete(recursive: true);
      });
      final fixture = LocalPayrollRepository(db, business: 'shop', owner: true);
      await tester.runAsync(() async {
      await LocalDocumentDetailCache.initialize(db);
      await db.customStatement("INSERT INTO local_jobs(id,business_id,access_scope,title,status,job_number) VALUES('job','shop','owner','Synthetic repair','open','J-TEST')");
      await db.customStatement("INSERT INTO local_documents(document_date,id,business_id,job_id,kind,document_number) VALUES('2026-11-09','invoice','shop','job','invoice','TEST-100')");
      for (final employee in ['a', 'b']) {
        await db.customStatement('INSERT INTO local_job_assignments(assignment_id,business_id,job_id,employee_id,employee_name) VALUES(?,?,?,?,?)',
          [employee, 'shop', 'job', employee, employee == 'a' ? 'Alice' : 'Bob']);
      }
      await LocalDocumentDetailCache(database: db).save('shop', 'invoice', {'id': 'invoice', 'kind': 'invoice',
        'job_id': 'job', 'lines': [{'id': 'labor', 'line_kind': 'labor', 'description': 'Shared repair', 'quantity': 1}]});
      // Payroll workweek is Monday-Friday. A Sunday completion is outside
      // the selected workweek and must not be offered for payment.
      final now = DateTime.now();
      final monday = DateTime(now.year, now.month, now.day)
          .subtract(Duration(days: now.weekday - DateTime.monday));
      final friday = monday.add(const Duration(days: 4));
      final today = friday.toIso8601String().split('T').first;
      for (final employee in ['a', 'b']) {
        await fixture.registerAssignedLabor(jobId: 'job', invoiceId: 'invoice', lineId: 'labor',
          employeeId: employee, employeeName: employee == 'a' ? 'Alice' : 'Bob', rateCents: 4000);
        final work = (await fixture.work(employee: employee)).single;
        await fixture.updateWork(work['id'] as String, 'In Progress', 0, today);
        await fixture.updateWork(work['id'] as String, 'Done', 100, today);
      }
      });
      Future<void> until(Finder finder) async {
        for (var i = 0; i < 150; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump(const Duration(milliseconds: 20));
          if (finder.evaluate().isNotEmpty) return;
        }
        expect(finder, findsWidgets, reason: tester.allWidgets.whereType<Text>().map((w) => w.data).join(' | '));
      }
      Widget screen({int tab = 0}) => MaterialApp(home: PayrollUiScope(
        database: db, unlock: unlock, connection: network, debugAllowOwnerView: true,
        child: OwnerPayrollScreen(
          businessId: 'shop', employeeId: 'a', employeeName: 'Alice', employeeRole: 'mechanic',
          database: db, unlockOwner: unlock, ownerConnection: network, initialTab: tab)));
      await tester.pumpWidget(screen());
      await until(find.textContaining('Currently Assigned Tasks'));
      for (final tab in ['Payroll', 'Taxes', 'Reports', 'Payroll']) {
        await tester.tap(find.text(tab));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Work'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Previous work week').hitTestable(), findsOneWidget);
        expect(find.textContaining('Currently Assigned Tasks'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.text('Payroll'));
      await tester.pumpAndSettle();
      expect(find.text('Work'), findsOneWidget);
      expect(find.text('Payroll'), findsOneWidget);
      expect(find.text('Reports'), findsOneWidget);
      final payrollList = find.descendant(
        of: find.byKey(const Key('employee-payroll-preparation')),
        matching: find.byWidgetPredicate(
          (widget) => widget is Scrollable && widget.axisDirection == AxisDirection.down,
        ),
      ).first;
      if (currentHolder) {
        // Owner bookkeeping must not require the employee to own a paired phone.
        await tester.tap(find.text('Payroll'));
        await tester.pumpAndSettle();
        LinearGradient headerGradient(String title) => [
          ...tester.widgetList<Container>(find.ancestor(of:find.text(title),
            matching:find.byType(Container))).map((w)=>w.decoration),
          ...tester.widgetList<Ink>(find.ancestor(of:find.text(title),
            matching:find.byType(Ink))).map((w)=>w.decoration),
        ].whereType<BoxDecoration>().map((d)=>d.gradient).whereType<LinearGradient>().first;
        await tester.scrollUntilVisible(find.text('Weekly Payment Summary'), 160,
          scrollable: payrollList);
        await tester.pumpAndSettle();
        final weeklyGradient = headerGradient('Weekly Payment Summary');
        expect(weeklyGradient.colors, const [
          Color(0xFF31A9D9), Color(0xFF2075BC), Color(0xFF174B92),
        ]);
        await tester.scrollUntilVisible(find.text('Advances & Repayments'), 220,
          scrollable: payrollList);
        await tester.ensureVisible(find.text('Advances & Repayments'));
        await tester.pumpAndSettle();
        final balanceGradient = headerGradient('Outstanding balance');
        expect(tester.widget<Text>(find.text('Outstanding balance')).style?.color, Colors.white);
        for (final color in balanceGradient.colors) {
          expect(1.05 / (color.computeLuminance() + 0.05), greaterThanOrEqualTo(4.5));
        }
        await tester.tap(find.text('Advances & Repayments'));
        await tester.pumpAndSettle();
        Finder outstanding(String amount) => find.byWidgetPredicate(
          (widget) => widget is Text &&
              widget.key == const Key('outstanding-advance-balance') &&
              widget.data == amount,
        );
        final adjust = find.text('Correct amount owed');
        await tester.ensureVisible(adjust);
        await tester.pumpAndSettle();
        await tester.tap(adjust);
        await tester.pumpAndSettle();
        final opening = find.widgetWithText(TextField, 'Opening amount owed');
        final saveBalance = find.widgetWithText(FilledButton, 'Save Balance');
        await tester.ensureVisible(opening);
        await tester.enterText(opening, '1600.00');
        await tester.pumpAndSettle();
        await until(find.text(r'Proposed balance: $1,600.00'));
        expect(outstanding(r'$0.00'), findsOneWidget);
        expect(find.text('Save Repayment'), findsNothing);

        final previousSize = tester.view.physicalSize;
        final previousPixelRatio = tester.view.devicePixelRatio;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        for (final width in [320.0, 360.0, 400.0]) {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 720);
          tester.view.viewInsets = const FakeViewPadding(bottom: 260);
          await tester.pumpAndSettle();
          await tester.ensureVisible(saveBalance);
          await tester.pumpAndSettle();
          expect(saveBalance.hitTestable(), findsOneWidget);
          expect(tester.getRect(opening).bottom, lessThan(tester.getTopLeft(saveBalance).dy));
          expect(tester.takeException(), isNull, reason: 'Keyboard open at ${width.toInt()}dp');
        }
        tester.view.resetViewInsets();
        tester.view.physicalSize = previousSize;
        tester.view.devicePixelRatio = previousPixelRatio;
        await tester.pumpAndSettle();
        await tester.ensureVisible(saveBalance);
        await tester.tap(saveBalance);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Confirm Balance'));
        await until(outstanding(r'$1,600.00'));
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();

        await tester.ensureVisible(adjust);
        await tester.tap(adjust);
        await tester.pumpAndSettle();
        final corrected = find.widgetWithText(TextField, 'New amount owed');
        final reason = find.widgetWithText(TextField, 'Adjustment reason (required)');
        await tester.ensureVisible(corrected);
        await tester.enterText(corrected, '1740.00');
        await tester.pumpAndSettle();
        expect(outstanding(r'$1,600.00'), findsOneWidget);
        expect(find.text(r'Proposed balance: $1,740.00'), findsOneWidget);
        expect(tester.widget<FilledButton>(saveBalance).onPressed, isNull);
        await tester.ensureVisible(reason);
        await tester.enterText(reason, 'Advance correction');
        await until(find.byWidgetPredicate(
          (widget) => widget is FilledButton && widget.onPressed != null &&
              widget.child is Text && (widget.child as Text).data == 'Save Balance',
        ));
        await tester.ensureVisible(saveBalance);
        await tester.pumpAndSettle();
        await tester.tap(saveBalance);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Confirm Balance'));
        await until(outstanding(r'$1,740.00'));
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();

        final record = find.text('Record separate repayment');
        await tester.ensureVisible(record);
        await tester.pumpAndSettle();
        await tester.tap(record);
        await tester.pumpAndSettle();
        final repayment = find.widgetWithText(TextField, 'Repayment amount');
        await tester.ensureVisible(repayment);
        await tester.pumpAndSettle();
        await tester.enterText(repayment, '140.00');
        await tester.pumpAndSettle();
        expect(find.byTooltip('Calculator for separate repayment'), findsOneWidget);
        final saveRepayment = find.widgetWithText(FilledButton, 'Save Repayment');
        await tester.ensureVisible(saveRepayment);
        await tester.pumpAndSettle();
        await tester.tap(saveRepayment);
        await tester.tap(saveRepayment, warnIfMissed: false);
        await until(outstanding(r'$1,600.00'));
        await tester.tap(find.text('Payroll'));
        await tester.pumpAndSettle();
        expect(find.text('Adjustments & repayment'), findsNothing);
        final calculated = find.text('Calculated payroll');
        final adjustment = find.widgetWithText(TextField, 'Pay adjustment (+/−)');
        tester.state<ScrollableState>(payrollList).position.jumpTo(0);
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(calculated, 120, scrollable: payrollList);
        await tester.pumpAndSettle();
        await tester.tap(calculated);
        await tester.pumpAndSettle();
        expect(adjustment, findsNothing);
        await tester.tap(calculated);
        await tester.pumpAndSettle();
        final calculator = find.byTooltip('Calculator for Pay adjustment (+/−)');
        await tester.ensureVisible(calculator);
        await tester.tap(calculator);
        await tester.pumpAndSettle();
        await tester.enterText(find.widgetWithText(TextField, 'Calculation'), '15 - 10');
        await tester.tap(find.text('Use Amount'));
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(adjustment).controller?.text, '5.00');
        await tester.enterText(find.widgetWithText(TextField, 'Reason for adjustment'), 'Bonus');
        await tester.pumpAndSettle();
        expect(find.text(r'Adjusted payroll · $45.00'), findsOneWidget);

        final paycheck = find.text('Deduct from paycheck');
        await tester.ensureVisible(paycheck);
        await tester.tap(paycheck);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byWidgetPredicate((widget) => widget is SegmentedButton<Object>),
            matching: find.byIcon(Icons.check_circle),
          ),
          findsOneWidget,
        );

        final deduction = find.widgetWithText(TextField, 'Amount to deduct');
        final apply = find.widgetWithText(FilledButton, 'Apply to payment');
        await tester.ensureVisible(deduction);
        final deductionController = tester.widget<TextField>(deduction).controller!;
        await tester.tap(deduction);
        await tester.pumpAndSettle();
        expect(deductionController.selection,
          TextSelection(baseOffset: 0, extentOffset: deductionController.text.length));
        await tester.enterText(deduction, '46.00');
        await tester.pumpAndSettle();
        expect(tester.widget<FilledButton>(apply).onPressed, isNull);
        await tester.enterText(deduction, '10.00');
        await tester.pumpAndSettle();
        expect(find.text('This paycheck'), findsOneWidget);
        expect(find.text(r'$35.00'), findsOneWidget);
        await tester.ensureVisible(apply);
        await tester.tap(apply);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          expect(await fixture.advance('a'), 160000);
          expect(await fixture.history('a'), isEmpty);
          expect(await fixture.repaymentHistory('a'), hasLength(1));
        });
      }
      // The recorded-labor review above WeeklyLaborReview makes the footer
      // scrollable on short phones; bring the existing payment action into
      // view before tapping it.
      final verify = find.byKey(const Key('verify-weekly-payment'));
      await tester.scrollUntilVisible(verify, 150, scrollable: payrollList);
      await tester.ensureVisible(verify);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(verify).onPressed, isNotNull);
      await tester.tap(verify);
      final reviewPayment = find.text('Review payment');
      await until(reviewPayment);
      expect(find.text(r'Calculated labor: $40.00'), findsOneWidget);
      await tester.ensureVisible(reviewPayment);
      await tester.tap(reviewPayment);
      final recordPayment = find.byKey(const Key('record-confirmed-payroll'));
      await until(recordPayment);
      await tester.pumpAndSettle();
      final confirmation = find.byKey(const Key('verify-payment-confirmation'));
      expect(find.descendant(of: confirmation, matching: find.byType(TextField)), findsNothing);
      expect(
        tester.widget<Text>(find.byKey(const Key('verify-amount-to-send'))).data,
        currentHolder ? r'$35.00' : r'$40.00',
      );
      await tester.ensureVisible(recordPayment);
      await tester.tap(recordPayment);
      if (currentHolder) {
        await until(find.text('Payment Recorded'));
        expect(find.text(r'Transferred: $35.00'), findsOneWidget);
        await tester.tap(find.widgetWithText(FilledButton, 'Done'));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.runAsync(() async {
          expect(await fixture.history('a'), hasLength(1));
          expect(await fixture.history('b'), isEmpty);
          expect((await fixture.work(employee: 'b')).single['remaining_cents'], 4000);
        });
        final repayments = find.text('Repayment history');
        await tester.scrollUntilVisible(repayments, -120, scrollable: payrollList);
        await tester.tap(repayments);
        final deduction = find.text(r'Payroll deduction: $10.00');
        await until(deduction);
        final row = find.ancestor(of: deduction, matching: find.byType(Row)).first;
        final date = find.descendant(of: row, matching: find.byType(Text)).last;
        expect(tester.widget<Text>(date).data, matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
        expect(tester.getCenter(date).dy, closeTo(tester.getCenter(deduction).dy, 1));
        expect(tester.getTopLeft(date).dx, greaterThan(tester.getCenter(deduction).dx));
      } else {
        await until(find.textContaining('Payment pending, not recorded'));
        expect(find.text('Payment Recorded'), findsNothing);
        await tester.runAsync(() async {
          expect(await fixture.history('a'), isEmpty);
          expect(await PayrollOwnerLedger(db, 'shop').pending(), hasLength(1));
        });
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(() async {
        await network.close(); await db.close();
        db = BriskersLocalDatabase(NativeDatabase(file));
        authority = lease();
        network = PayrollOwnerLan(lease: authority, database: db, actor: 'owner', approve: (_) async => null);
      });
      await tester.pumpWidget(screen(tab: 2));
      await until(find.text(currentHolder ? 'Payment history' : 'Connect'));
      if (currentHolder) {
        await tester.runAsync(() async {
          final saved = await LocalPayrollRepository(db, business: 'shop', owner: true).history('a');
          expect(saved, hasLength(1)); expect(saved.single['net'], 3500);
          expect(saved.single['repayment'], 1000);
          final reopened = LocalPayrollRepository(db, business: 'shop', owner: true);
          expect(await reopened.openingAdvance('a'), 160000);
          expect(await reopened.advance('a'), 159000);
          expect((await reopened.advanceAdjustments('a')).single['reason'], 'Advance correction');
          expect(await reopened.repaymentHistory('a'), hasLength(1));
        });
      } else {
        expect(find.textContaining('payment request(s) pending'), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 500));
      expect(devicePromptCount, 0,
        reason: 'Payroll, advances, repayments, actual payment and restart should use only the existing Briskers Owner login');
      expect(tester.takeException(), isNull);
    }, timeout: const Timeout(Duration(minutes: 2)));
  }
}
