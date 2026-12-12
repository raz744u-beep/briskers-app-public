import 'dart:async';

import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'support/handoff_qa_fonts.dart';
import 'package:briskers_app/core/briskers_colors.dart';
import 'package:briskers_app/core/owner_report_models.dart';
import 'package:briskers_app/local/briskers_local_database.dart' show BriskersLocalDatabase;
import 'package:briskers_app/screens/jobs/job_document_screen.dart';
import 'package:briskers_app/screens/reports/owner_reports_screen.dart';
import 'package:briskers_app/screens/reports/owner_report_transactions_screen.dart';
import 'package:briskers_app/services/local_owner_reports.dart';
import 'package:briskers_app/widgets/briskers_curved_tabs.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SavedReports extends LocalOwnerReports {
  SavedReports(BriskersLocalDatabase database, this.snapshot) : super(database: database);
  OwnerReportData snapshot;
  int reads = 0;
  final updates = StreamController<void>.broadcast();
  Completer<OwnerReportData>? nextRead;

  @override
  Stream<void> changes() => updates.stream;

  @override
  Future<OwnerReportData> load(String business, {required bool isOwner}) async {
    reads++;
    final delayed = nextRead;
    nextRead = null;
    return delayed == null ? snapshot : await delayed.future;
  }
}

OwnerReportData fixture() => OwnerReportData(business:'shop', invoices:[
  {'id':'invoice','kind':'invoice','business_id':'shop','customer_id':'c','customer_name':'Jennifer',
    'document_number':'6380','document_date':'2026-11-19','total_amount':108,'tax_amount':8,
    'lines':[{'id':'part','name':'Water pump','item_id':'pump','quantity':1,'unit_price':100,'unit_cost':50}]},
],transactions:[
  {'id':'income','document_id':'invoice','direction':'income','amount':50,'transaction_date':'2026-11-19'},
  {'id':'expense','direction':'expense','amount':20,'transaction_date':'2026-11-19'},
],jobs:[],expenses:[],labor:[]);

void main() {
  testWidgets('Quick View opens immediately with four placeholders on a cold start', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final report = Completer<OwnerQuickViewSnapshot?>();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => OwnerReportsScreen.showQuickView(
              context,
              snapshot: report.future,
              cached: null,
              reload: () async => fixture(),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final overlay = find.byType(Dialog);
    expect(find.descendant(of: overlay, matching: find.text('—')),
      findsNWidgets(4));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.tap(find.byTooltip('Close Quick View'));
    await tester.pumpAndSettle();
    expect(overlay, findsNothing);
    report.complete(null);
  });


  testWidgets('Quick View drill-down returns to the same tile overlay', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final data = fixture();
    data.transactions.add({
      'id': 'second-expense',
      'direction': 'expense',
      'counterparty': 'Second vendor',
      'amount': 12.5,
      'transaction_date': '2026-11-21',
    });
    final snapshot = OwnerReportsScreen.prepareQuickView(data, [
      OwnerReportMetric.billedGross, OwnerReportMetric.expenses,
      OwnerReportMetric.net, OwnerReportMetric.projected,
    ], ReportPeriod(DateTime(2026, 11), DateTime(2026, 11, 30)));
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) =>
      Scaffold(body: TextButton(onPressed: () => OwnerReportsScreen.showQuickView(
        context, snapshot: Future.value(snapshot), cached: snapshot,
        reload: () async => snapshot.data,
      ), child: const Text('Open'))),
    )));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Projected Net Income'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Current open jobs'), findsWidgets);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Close Quick View'), findsOneWidget);
    await tester.tap(find.text('Total Expenses'));
    await tester.pumpAndSettle();
    final pink = tester.widget<ListTile>(find.byKey(const ValueKey(('striped-expense', 0))));
    final white = tester.widget<ListTile>(find.byKey(const ValueKey(('striped-expense', 1))));
    expect(pink.tileColor, BriskersColors.ownerAttentionSurface);
    expect(white.tileColor, isNull);
    expect(find.text('Nov 21, 2026'), findsOneWidget);
    expect(find.text(r'$12.50'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Invoiced Total'));
    await tester.pumpAndSettle();
    expect(find.text('Sales Register'), findsOneWidget);
    Navigator.of(tester.element(find.byType(OwnerReportTransactionsScreen))).pop();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Close Quick View'), findsOneWidget);
  });

  testWidgets('Quick View balance due refreshes after returning from an invoice', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final saved = fixture();
    OwnerReportData report({required bool closed}) => OwnerReportData(
      business: 'shop',
      invoices: [
        {
          ...saved.invoices.single,
          'status': closed ? 'closed' : 'open',
          'paid_amount': closed ? 108 : 50,
        },
        {
          'id': 'remaining',
          'kind': 'invoice',
          'customer_name': 'Second customer',
          'document_number': '6379',
          'document_date': '2026-11-18',
          'status': 'open',
          'total_amount': 25,
          'tax_amount': 0,
          'paid_amount': 0,
        },
      ],
      jobs: [],
      expenses: [],
      labor: [],
      transactions: saved.transactions,
    );
    final openReport = report(closed: false);
    final snapshot = OwnerReportsScreen.prepareQuickView(
      openReport,
      [OwnerReportMetric.balanceDue],
      ReportPeriod(DateTime(2026, 11), DateTime(2026, 11, 30)),
    );
    final earlyRead = Completer<OwnerReportData>();
    var reads = 0;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) => Scaffold(
        body: TextButton(
          onPressed: () => OwnerReportsScreen.showQuickView(
            context,
            snapshot: Future.value(snapshot),
            cached: snapshot,
            reload: () {
              reads++;
              return reads == 1
                  ? earlyRead.future
                  : Future.value(report(closed: true));
            },
          ),
          child: const Text('Open Quick View'),
        ),
      )),
    ));
    await tester.tap(find.text('Open Quick View'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Balance Due'));
    await tester.pumpAndSettle();
    expect(find.text(r'$83.00'), findsOneWidget);

    // Finish a manual read with pre-close figures after returning from the
    // invoice. Only the read that started after returning can replace totals.
    await tester.tap(find.byTooltip('Refresh local transactions'));
    await tester.pump();
    expect(reads, 1);
    final invoice = find.text('#6380 · Jennifer');
    await tester.tap(invoice);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final document = find.byType(JobDocumentScreen);
    expect(tester.widget<JobDocumentScreen>(document).documentId, 'invoice');
    Navigator.of(tester.element(document)).pop();
    await tester.pumpAndSettle();

    expect(reads, 2);
    expect(invoice, findsNothing);
    expect(find.text('#6379 · Second customer'), findsOneWidget);
    expect(find.text(r'$83.00'), findsNothing);
    expect(find.text(r'$25.00'), findsNWidgets(2));
    expect(find.text('Invoices with balance due'), findsOneWidget);

    earlyRead.complete(openReport);
    await tester.pumpAndSettle();
    expect(invoice, findsNothing);
    expect(find.text(r'$25.00'), findsNWidgets(2));
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  late BriskersLocalDatabase db;
  late SavedReports reports;
  setUp(() {
    SharedPreferences.setMockInitialValues({'owner_reports_overview_v1:shop':
      '{"preset":"custom","start":"2026-11-01","end":"2026-11-30"}'});
    db=BriskersLocalDatabase(NativeDatabase.memory());
    reports=SavedReports(db,fixture());
  });
  tearDown(() async {
    await reports.updates.close();
    await db.close();
  });
  Future<void> open(WidgetTester tester, {bool owner=true}) async {
    await tester.pumpWidget(MaterialApp(home:OwnerReportsScreen(businessId:'shop',isOwner:owner,
      repository:reports,sharedBottomNavigationBar:const SizedBox(key:ValueKey('installed-dock'),height:70,child:Text('Existing navigation')))));
    await tester.pumpAndSettle();
    for (var i=0; i<20 && find.text('Reading local reports…').evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds:20));
    }
    expect(find.text('Reading local reports…'),findsNothing);
  }
  Future<void> tab(WidgetTester tester, String title) async {
    final finder=find.descendant(of:find.byType(BriskersCurvedTabs),matching:find.text(title));
    await tester.ensureVisible(finder); await tester.tap(finder); await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byKey(const ValueKey('report-date-range'))).dy,greaterThanOrEqualTo(120));
  }
  testWidgets('payment reconciliation ties the difference to payment and invoice rows', (tester) async {
    tester.view.physicalSize = const Size(360, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(loadHandoffFonts);
    final boundary = GlobalKey();
    final data = OwnerReportData(business: 'shop', invoices: [
      {'id': 'older', 'kind': 'invoice', 'document_number': '6100', 'customer_name': 'Earlier customer',
       'document_date': '2025-12-20', 'total_amount': 100, 'paid_amount': 100},
      {'id': 'current', 'kind': 'invoice', 'document_number': '6200', 'customer_name': 'Current customer',
       'document_date': '2026-01-01', 'total_amount': 200, 'paid_amount': 100},
    ], transactions: [
      {'id': 'one', 'direction': 'income', 'document_id': 'older', 'amount': 100, 'transaction_date': '2026-01-02'},
      {'id': 'two', 'direction': 'income', 'document_id': 'current', 'amount': 90, 'transaction_date': '2026-01-03'},
      {'id': 'other', 'direction': 'income', 'amount': 20, 'transaction_date': '2026-01-03'},
      {'id': 'historical-review', 'direction': 'income', 'amount': 25,
       'transaction_date': '2025-12-10', 'counterparty': 'Historical payment',
       '_report_payment_review': true, '_report_payment_issue': 'duplicate_ledger_reference'},
    ], jobs: [], expenses: [], labor: []);
    await tester.pumpWidget(RepaintBoundary(key: boundary, child: MaterialApp(
      debugShowCheckedModeBanner: false, theme: ThemeData(fontFamily: 'Roboto'),
      home: OwnerReportTransactionsScreen(
      businessId: 'shop', isOwner: true, data: data,
      period: ReportPeriod(DateTime(2026), DateTime(2026, 2)),
      initialBasis: ReportTransactionBasis.payments, showReconciliation: true,
    ))));
    await tester.pumpAndSettle();
    expect(find.text(r'$210.00'), findsOneWidget);
    expect(find.text(r'$110.00'), findsOneWidget);
    expect(find.text(r'-$10.00'), findsOneWidget);
    final gradient = find.byWidgetPredicate((widget) => widget is DecoratedBox &&
      widget.decoration is BoxDecoration &&
      (widget.decoration as BoxDecoration).gradient == BriskersColors.blueHeader);
    for (final title in [
      'Compare payment and invoice totals', 'Payment checks',
      'Differences on invoices in this period', 'Payments on earlier invoices',
      'Payments on later invoices', 'Income without a dated invoice link',
    ]) {
      expect(find.ancestor(of: find.text(title), matching: gradient), findsOneWidget);
      expect(tester.widget<Text>(find.text(title)).style!.color, Colors.white);
    }
    expect(tester.widget<Icon>(find.byIcon(Icons.check_circle_outline)).color,
        BriskersColors.tabGreen);
    expect(find.ancestor(of: find.text('Payments on later invoices'),
      matching: find.byType(ExpansionTile)), findsNothing);
    expect(tester.widget<Text>(find.text('Difference')).style!.color,
        BriskersColors.tabPurple);
    final differences = find.text('Differences on invoices in this period');
    final earlier = find.text('Payments on earlier invoices');
    expect(tester.getTopLeft(differences).dy, lessThan(tester.getTopLeft(earlier).dy));
    await tester.tap(differences);
    await tester.pumpAndSettle();
    expect(find.text('#6200 · Current customer'), findsOneWidget);
    await tester.runAsync(() async {
      final render = boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final file = File('build/payroll-qa/owner-reports-payment-reconciliation.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
    });
    await tester.tap(differences);
    await tester.pumpAndSettle();
    await tester.ensureVisible(earlier);
    await tester.tap(earlier);
    await tester.pumpAndSettle();
    expect(find.text('#6100 · Earlier customer'), findsOneWidget);
    expect(tester.widget<ListTile>(find.ancestor(of: find.text('#6100 · Earlier customer'),
        matching: find.byType(ListTile)).first).onTap, isNotNull);
    final checks = find.text('Payment checks');
    await tester.ensureVisible(checks);
    await tester.tap(checks);
    await tester.pumpAndSettle();
    expect(find.text('No payments need review.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('register-period-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All saved history'));
    await tester.pumpAndSettle();
    expect(find.text('Historical payment'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('reconciliation opens its balance list and refreshes after a write-off', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final saved = fixture();
    const dock = SizedBox(height: 40, key: ValueKey('reconciliation-dock'));
    var writtenOff = false;
    OwnerReportData snapshot() => OwnerReportData(
      business: 'shop',
      invoices: [
        {
          ...saved.invoices.single,
          'paid_amount': 50,
          if (writtenOff) ...{
            'status': 'closed',
            '_uncollectible_cents': 5800,
            '_uncollectible_date': '2026-12-01',
          },
        },
        {
          ...saved.invoices.single,
          'id': 'earlier-invoice',
          'document_number': '6000',
          'document_date': '2026-10-19',
          'paid_amount': 0,
        },
      ],
      transactions: saved.transactions,
      jobs: [],
      expenses: [],
      labor: [],
    );
    await tester.pumpWidget(MaterialApp(
      home: OwnerReportTransactionsScreen(
        businessId: 'shop',
        isOwner: true,
        data: snapshot(),
        period: ReportPeriod(DateTime(2026, 11), DateTime(2026, 11, 30)),
        initialBasis: ReportTransactionBasis.payments,
        showReconciliation: true,
        reload: () async => snapshot(),
        sharedBottomNavigationBar: dock,
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text(r'$58.00'), findsOneWidget);
    await tester.tap(find.byTooltip('View invoices with a balance due'));
    await tester.pumpAndSettle();

    expect(find.text('Invoices with balance due'), findsOneWidget);
    expect(find.text('Nov 1 – Nov 30, 2026'), findsOneWidget);
    expect(find.byKey(const ValueKey('reconciliation-dock')), findsOneWidget);
    expect(find.text('#6000 · Jennifer'), findsNothing);
    final invoice = find.widgetWithText(ListTile, '#6380 · Jennifer');
    expect(find.ancestor(of: invoice, matching: find.byType(Card)), findsOneWidget);
    expect(find.text(r'$58.00'), findsNWidgets(2));
    await tester.tap(invoice);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final document = find.byType(JobDocumentScreen);
    expect(tester.widget<JobDocumentScreen>(document).initialTab, 'payment');

    writtenOff = true;
    Navigator.of(tester.element(document)).pop();
    await tester.pumpAndSettle();
    expect(invoice, findsNothing);
    expect(find.text('No invoices have a verified balance due in this period.'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Payment Reconciliation'), findsOneWidget);
    expect(find.text(r'$58.00'), findsNothing);
    expect(find.text(r'$0.00'), findsWidgets);
  });

  testWidgets('reconciliation excludes a confirmed two-cent match and keeps genuine differences', (tester) async {
    tester.view.physicalSize = const Size(360, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final data = OwnerReportData(business: 'shop', invoices: [
      {'id': 'closed', 'kind': 'invoice', 'document_number': '6357',
       'customer_name': 'Matched customer', 'status': 'closed',
       'document_date': '2026-10-28', 'total_amount': 1637.63, 'paid_amount': 1637.63},
      {'id': 'open', 'kind': 'invoice', 'document_number': '6400',
       'customer_name': 'Unmatched customer', 'status': 'issued',
       'document_date': '2026-11-01', 'total_amount': 100, 'paid_amount': 95},
    ], transactions: [
      {'id': 'historic', 'direction': 'income', 'document_id': 'closed',
       'amount': 1637.61, 'transaction_date': '2026-11-03',
       '_report_confirmed_payment_match': (
          invoiceId: 'closed', receiptId: 'cash', transactionId: 'historic',
          date: '2026-11-03', receiptCents: 163763, ledgerCents: 163761,
       )},
      {'id': 'other', 'direction': 'income', 'document_id': 'open',
       'amount': 94.99, 'transaction_date': '2026-11-03'},
    ], jobs: [], expenses: [], labor: []);
    Widget reconciliation(OwnerReportData snapshot) => MaterialApp(
      home: OwnerReportTransactionsScreen(
        key: ValueKey(snapshot),
        businessId: 'shop',
        isOwner: true,
        data: snapshot,
        period: ReportPeriod(DateTime(2026, 10), DateTime(2026, 12)),
        initialBasis: ReportTransactionBasis.payments,
        showReconciliation: true,
      ),
    );
    Finder headlineAmount(String value) => find.descendant(
      of: find.ancestor(
        of: find.text('Difference after matches'),
        matching: find.byType(InkWell),
      ).first,
      matching: find.text(value),
    );
    await tester.pumpWidget(reconciliation(data));
    await tester.pumpAndSettle();

    expect(find.text(r'$1,732.60'), findsOneWidget);
    expect(find.text(r'$1,732.63'), findsOneWidget);
    expect(headlineAmount(r'-$0.01'), findsOneWidget);
    expect(find.text(r'-$0.03'), findsNothing);
    expect(find.text('Unexplained difference'), findsNothing);
    final current = find.text('Differences on invoices in this period');
    await tester.ensureVisible(current);
    await tester.tap(current);
    await tester.pumpAndSettle();
    final label = find.text('#6400 · Unmatched customer');
    expect(label, findsOneWidget);
    expect(find.text('#6357 · Matched customer'), findsNothing);
    final tile = tester.widget<ListTile>(
      find.ancestor(of: label, matching: find.byType(ListTile)).first,
    );
    expect((tile.trailing as Text).style!.fontSize,
      (tile.title as Text).style!.fontSize);

    final bottom = find.text('Income without a dated invoice link');
    await tester.scrollUntilVisible(bottom, 150);
    await tester.pumpAndSettle();
    expect(bottom.hitTestable(), findsOneWidget);
    expect(find.text('Matched one-cent differences'), findsNothing);
    expect(find.text('#6357 · Matched customer'), findsNothing);

    await tester.pumpWidget(reconciliation(OwnerReportData(
      business: 'shop',
      invoices: data.invoices,
      transactions: [
        data.transactions.first,
        {...data.transactions.last, 'amount': 95},
      ],
      jobs: [],
      expenses: [],
      labor: [],
    )));
    await tester.pumpAndSettle();
    expect(headlineAmount(r'$0.00'), findsOneWidget);
    expect(find.text('#6357 · Matched customer'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('report tabs use the employee palette and matching stripe', (tester) async {
    tester.view.physicalSize = const Size(375, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await open(tester);

    const colors = {
      'Overview': BriskersColors.tabBlue,
      'Financial': BriskersColors.tabGreen,
      'Taxes': BriskersColors.tabGray,
      'Customers': BriskersColors.tabPurple,
      'Items': BriskersColors.tabBlue,
    };
    for (final entry in colors.entries) {
      await tab(tester, entry.key);
      final stripe = tester.widget<ColoredBox>(
        find.byKey(const ValueKey('profile-tabs-stripe')),
      );
      expect(stripe.color, entry.value);
      for (final label in colors.keys) {
        final background = tester.widget<Container>(
          find.byKey(ValueKey('profile-tab-$label')),
        ).decoration as BoxDecoration;
        if (label == entry.key) {
          expect(background.color, entry.value);
        } else {
          expect(background.gradient, isA<LinearGradient>());
        }
      }
    }
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('verified income and review filter fit the phone layout', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({'owner_reports_overview_v1:shop':
      '{"preset":"custom","start":"2026-11-01","end":"2026-11-30","tiles":["income","expenses","sales","salesTax"]}'});
    reports = SavedReports(db, OwnerReportData(
      business: 'shop', invoices: [], jobs: [], expenses: [], labor: [],
      transactions: [
        {'id': 'good', 'direction': 'income', 'transaction_date': '2026-11-03',
          'amount': 50, 'counterparty': 'Confirmed customer'},
        {'id': 'flagged', 'direction': 'income', 'transaction_date': '2026-11-04',
          'amount': 80, 'counterparty': 'Flagged customer', '_report_payment_review': true},
      ],
    ));
    await open(tester);
    final income = find.text('Verified Income');
    expect(tester.widget<Text>(income).maxLines, 1);
    expect(find.text(r'$50.00'), findsOneWidget);
    expect(find.text('Paid Invoice Tax'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Review payments'));
    await tester.pumpAndSettle();
    expect(find.text('Flagged customer'), findsOneWidget);
    expect(find.text('Confirmed customer'), findsNothing);
    expect(find.textContaining('Payment reference could not be matched'), findsOneWidget);
    expect(find.text('Verified income'), findsOneWidget);
    expect(find.byTooltip('Show all payments'), findsOneWidget);
    await tester.tap(find.text('Payments to review'));
    await tester.pumpAndSettle();
    expect(find.text('Confirmed customer'), findsOneWidget);
    await tester.tap(find.text('Payments to review'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Flagged customer'));
    await tester.pumpAndSettle();
    expect(find.text('Payment review'), findsOneWidget);
    expect(find.text('The linked invoice is unavailable in saved records.'), findsOneWidget);
    expect(find.text('View invoice payments'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('linked payment review details open the exact invoice Payment tab', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final saved = fixture();
    final report = OwnerReportData(
      business: 'shop', invoices: saved.invoices, jobs: [], labor: [], expenses: [],
      transactions: [
        ...saved.transactions,
        {
          'id': 'held', 'document_id': 'invoice', 'amount': 50,
          'direction': 'income', 'transaction_date': '2026-11-19',
          '_report_receipt_id': 'saved-reference',
          '_report_payment_review': true,
          '_report_payment_issue': 'missing_ledger_link',
          '_report_payment_match_blocker':
              'The saved income entry already has a payment reference or receipt link.',
          '_report_payment_candidates': [
            {'id': 'income', 'amount': 50, 'transaction_date': '2026-11-19'},
          ],
        },
      ],
    );
    await tester.pumpWidget(MaterialApp(home: OwnerReportTransactionsScreen(
      businessId: 'shop', isOwner: true, data: report,
      period: ReportPeriod(DateTime(2026, 11, 1), DateTime(2026, 11, 30)),
      initialBasis: ReportTransactionBasis.payments, initialReviewOnly: true,
    )));
    await tester.tap(find.text('#6380 · Jennifer'));
    await tester.pumpAndSettle();
    expect(find.text('Saved ledger entries to check'), findsOneWidget);
    expect(find.text('Receipt reference saved-reference'), findsOneWidget);
    expect(find.text('The saved income entry already has a payment reference or receipt link.'),
      findsOneWidget);
    expect(find.text('Mark as same payment'), findsNothing);
    await tester.tap(find.text('View invoice payments'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final invoice = tester.widget<JobDocumentScreen>(find.byType(JobDocumentScreen));
    expect(invoice.documentId, 'invoice');
    expect(invoice.initialTab, 'payment');
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Owner confirms a receipt from invoice-scoped payment review at phone width', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const match = (
      invoiceId: 'invoice', receiptId: 'receipt', transactionId: 'income',
      date: '2026-11-19', receiptCents: 5001, ledgerCents: 5000,
    );
    final saved = fixture();
    OwnerReportData snapshot(bool confirmed) => OwnerReportData(
      business: 'shop', invoices: saved.invoices, jobs: [], labor: [], expenses: [],
      transactions: [
        ...saved.transactions,
        {
          'id': 'unrelated', 'document_id': 'unrelated-invoice', 'amount': 23,
          'direction': 'income', 'transaction_date': '2026-11-19',
          'counterparty': 'Unrelated customer', '_report_payment_review': true,
        },
        if (!confirmed)
          {
            'id': 'held', 'document_id': 'invoice', 'amount': 50.01,
            'direction': 'income', 'transaction_date': '2026-11-19',
            '_report_payment_review': true,
            '_report_payment_issue': 'missing_ledger_link',
            '_report_payment_match_candidate': match,
          },
      ],
    );
    var confirmed = false;
    await tester.pumpWidget(MaterialApp(home: OwnerReportTransactionsScreen(
      businessId: 'shop', isOwner: true, data: snapshot(false),
      period: ReportPeriod(DateTime(2026, 11, 1), DateTime(2026, 11, 30)),
      initialBasis: ReportTransactionBasis.payments, initialReviewOnly: true,
      focusedInvoiceId: 'invoice',
      reload: () async => snapshot(confirmed),
      onSetPaymentMatch: (pair, confirm) async {
        expect(pair, match);
        confirmed = confirm;
      },
    )));
    expect(find.text('Unrelated customer'), findsNothing);
    await tester.tap(find.text('#6380 · Jennifer'));
    await tester.pumpAndSettle();
    expect(find.textContaining(r'Receipt $50.01. Ledger $50.00.'), findsOneWidget);
    await tester.tap(find.text('Mark as same payment'));
    await tester.pumpAndSettle();
    expect(confirmed, isTrue);
    expect(find.text('No saved payment matches need review on this invoice.'), findsOneWidget);
    expect(find.byTooltip('Review payments'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('overview has six configurable compact tiles and the existing dock', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    reports.snapshot.invoices.single['job_id'] = 'known';
    reports.snapshot.jobs.addAll([
      {'id': 'known', 'status': 'in_progress'},
      {'id': 'missing', 'status': 'open'},
    ]);
    reports.snapshot.invoices.add({
      'id': 'missing-invoice', 'kind': 'invoice', 'job_id': 'missing',
      'document_number': '6395', 'document_date': '2026-11-20',
      'status': 'open', 'lines': const [],
    });
    await open(tester);
    expect(find.byKey(const ValueKey('installed-dock')),findsOneWidget);
    expect(find.byType(BriskersCurvedTabs),findsOneWidget);
    expect(find.text('Income Received'),findsOneWidget);
    expect(find.text('Sales Excl. Tax'),findsNWidgets(2));
    for (var i = 0; i < 6; i++) {
      final tile = find.byKey(ValueKey('overview-report-tile-$i'));
      expect(tile, findsOneWidget);
      expect(tester.getSize(tile).height, 100);
      expect(find.descendant(
        of: tile,
        matching: find.byWidgetPredicate(
          (widget) => widget is Container &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).gradient is LinearGradient,
        ),
      ), findsOneWidget);
    }
    expect(find.byTooltip('Change report'), findsNWidgets(6));
    expect(find.text('Filters'),findsNothing); expect(find.text('Export'),findsNothing);
    await tester.tap(find.byKey(const ValueKey('edit-overview-report-tile-0')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('choose-report-projected')));
    await tester.tap(find.byKey(const ValueKey('choose-report-projected')));
    await tester.pumpAndSettle();
    expect(find.text('Projected Net Income'),findsOneWidget);
    final projected = find.byKey(const ValueKey('overview-report-tile-0'));
    expect(find.descendant(of: projected, matching: find.text(r'$100.00')), findsOneWidget);
    expect(find.text('Partial · 1 of 2 open jobs'), findsOneWidget);
    await tester.tap(find.text('Projected Net Income'));
    await tester.pumpAndSettle();
    expect(find.text('1 of 2 open jobs included'), findsOneWidget);
    expect(find.text('Projected net'), findsOneWidget);
    expect(find.text('This job is excluded from the projection.'), findsOneWidget);
    expect(find.byTooltip('Close Projected Net Income'), findsOneWidget);
    expect(find.text('Sales or tax details are not recorded.'), findsOneWidget);
    expect(find.text('Invoice total or tax details are missing.'), findsOneWidget);
    final problemInvoice = find.text('Invoice #6395');
    await tester.ensureVisible(problemInvoice);
    await tester.tap(problemInvoice);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final invoicePage = tester.widget<JobDocumentScreen>(find.byType(JobDocumentScreen));
    expect(invoicePage.documentId, 'missing-invoice');
    expect(invoicePage.initialTab, 'items');
    Navigator.of(tester.element(find.byType(JobDocumentScreen))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(JobDocumentScreen), findsNothing);
    expect(problemInvoice, findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('edit-overview-report-tile-1')));
    await tester.pumpAndSettle();
    final option = find.byKey(const ValueKey('choose-report-balanceDue'));
    await tester.ensureVisible(option);
    await tester.tap(option);
    await tester.pumpAndSettle();
    final balance = find.byKey(const ValueKey('overview-report-tile-1'));
    expect(find.descendant(of: balance, matching: find.text(r'$58.00')), findsOneWidget);
    await tester.tap(find.text('Balance Due'));
    await tester.pumpAndSettle();
    expect(find.text('Invoices with balance due'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    for (final (slot, metric) in [
      (4, OwnerReportMetric.jobProfitMargin),
      (5, OwnerReportMetric.averageJobProfit),
    ]) {
      final edit = find.byKey(ValueKey('edit-overview-report-tile-$slot'));
      await tester.ensureVisible(edit);
      await tester.tap(edit);
      await tester.pumpAndSettle();
      final report = find.byKey(ValueKey('choose-report-${metric.name}'));
      await tester.ensureVisible(report);
      await tester.tap(report);
      await tester.pumpAndSettle();
      expect(find.descendant(
        of: find.byKey(ValueKey('overview-report-tile-$slot')),
        matching: find.text(metric.label),
      ), findsOneWidget);
    }
    // Fixed customer/item summaries never acquire Overview's metric or edit control.
    await tab(tester,'Customers');
    expect(find.text('Total\nCustomers'),findsOneWidget);
    expect(find.text('Projected Net Income'),findsNothing);
    expect(find.byTooltip('Change report'),findsNothing);
    await tab(tester,'Items');
    expect(find.text('Top-Selling Items'),findsOneWidget);
    expect(find.text('Projected Net Income'),findsNothing);
    expect(find.byTooltip('Change report'),findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('combined labor details show full revenue and cost coverage at phone width', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    reports = SavedReports(db, OwnerReportData(
      business: 'shop', transactions: [], jobs: [], expenses: [],
      invoices: [
        {
          ...fixture().invoices.single,
          'lines': [
            {'id': 'costed', 'item_id': 'catalog-labor', 'name': 'Labor',
              'line_kind': 'labor', 'quantity': 2, 'net_amount': 300},
            {'id': 'manual', 'name': 'Labor', 'quantity': 1, 'net_amount': 150},
          ],
        },
      ],
      labor: [
        {'allocation_id': 'saved-cost', 'source_line_id': 'costed', 'invoice_id': 'invoice',
          'source_active': 1, 'paid_minutes': 120, 'paid_cents': 8000,
          'completed': 1, 'actual_minutes': 120},
      ],
    ));
    await open(tester);
    await tab(tester, 'Items');
    for (final title in ['Items Sold\nParts / Materials', 'Item Revenue\nSales Excl. Tax', 'Avg. Sale\nper Item']) {
      final label = find.text(title);
      final tile = find.ancestor(of: label, matching: find.byType(Material)).first;
      expect(tester.getCenter(label).dx, closeTo(tester.getCenter(tile).dx, 0.5));
      expect(tester.widget<Text>(label).textAlign, TextAlign.center);
    }
    final labor = find.text('Labor');
    await tester.drag(
      find.byKey(const ValueKey('owner-report-body-5')),
      const Offset(0, -280),
    );
    await tester.pumpAndSettle();
    expect(labor, findsOneWidget);
    await tester.tap(labor.hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('Billed hours: 3'), findsOneWidget);
    expect(find.textContaining(r'Revenue excluding tax: $450.00'), findsOneWidget);
    expect(find.text('Recorded costs on 1 of 2 labor lines'), findsOneWidget);
    expect(find.textContaining(r'Profit: $220.00'), findsOneWidget);
    expect(find.textContaining('Margin: 73.3%'), findsOneWidget);
    expect(find.text('Invoice #6380 · Jennifer'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('item ranking shows partial costs and puts unknown figures last', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    reports = SavedReports(db, OwnerReportData(
      business: 'shop', transactions: [], jobs: [], labor: [],
      expenses: [{'id': 'saved-expense', 'document_id': 'invoice', 'amount': 45}],
      invoices: [
        {
          ...fixture().invoices.single,
          'lines': [
            {'id': 'unknown', 'name': 'Unknown part', 'quantity': 1, 'net_amount': 400},
            {'id': 'partial', 'name': 'Partial part', 'quantity': 1, 'net_amount': 90, 'unit_cost': 30},
            {'id': 'partial-uncosted', 'name': 'Partial part', 'quantity': 1, 'net_amount': 90},
            {'id': 'loss', 'name': 'Loss part', 'quantity': 1, 'net_amount': 20, 'unit_cost': 25},
          ],
        },
      ],
    ));
    await open(tester);
    await tab(tester, 'Items');
    await tester.drag(
      find.byKey(const ValueKey('owner-report-body-5')),
      const Offset(0, -310),
    );
    await tester.pumpAndSettle();

    Future<void> selectRank(String current, String next) async {
      final selector = find.byWidgetPredicate((widget) =>
          widget is DropdownButton<String> && widget.value == current);
      await tester.tap(selector.hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.text(next).last);
      await tester.pumpAndSettle();
    }

    await selectRank('Revenue', 'Cost');
    expect(find.text(r'$30.00' '\nPartial'), findsOneWidget);
    await selectRank('Cost', 'Profit');
    expect(find.text(r'$60.00' '\nPartial'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Loss part')).dy,
        lessThan(tester.getTopLeft(find.text('Unknown part')).dy));
    await tester.tap(find.text('Unknown part').hitTestable());
    await tester.pumpAndSettle();
    expect(find.textContaining('Saved expenses without an item link'), findsNothing);
    expect(find.text('Invoice #6380 · Jennifer'), findsNothing);
    expect(find.descendant(
      of: find.byType(Dialog),
      matching: find.textContaining('Cost: Not recorded'),
    ), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('item details identify the costs recovered from a reviewed receipt', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    reports = SavedReports(db, OwnerReportData(
      business: 'shop', jobs: [], labor: [],
      invoices: [
        {
          ...fixture().invoices.single,
          'lines': [
            {'id': 'pump', 'name': 'Water pump', 'description': 'Electric coolant pump', 'quantity': 1, 'net_amount': 200},
          ],
        },
      ],
      expenses: [{'id': 'receipt', 'document_id': 'invoice', 'amount': 80}],
      transactions: [
        {'id': 'receipt', 'direction': 'expense', 'amount': 80,
          'receipt_extraction': {'review_confirmed': true, 'items': [
            {'description': 'Electric coolant pump', 'quantity': 1, 'total_amount': 80},
          ]}},
      ],
    ));
    await open(tester);
    await tab(tester, 'Items');
    await tester.drag(
      find.byKey(const ValueKey('owner-report-body-5')),
      const Offset(0, -280),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Water pump').hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('Vendor receipt matches included on 1 of 1 item lines.'), findsOneWidget);
    expect(find.descendant(
      of: find.byType(Dialog),
      matching: find.textContaining(r'Cost: $80.00'),
    ), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('customer summary tiles center and invoice amounts match the invoice label', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final sample = fixture();
    reports = SavedReports(db, OwnerReportData(
      business: 'shop',
      transactions: sample.transactions,
      invoices: [{...sample.invoices.single, 'job_id': 'sample-job'}],
      jobs: [{'id': 'sample-job'}],
      expenses: [{'id': 'parts-cost', 'job_id': 'sample-job', 'amount': 40}],
      labor: [],
    ));
    await open(tester);
    await tab(tester, 'Customers');
    for (final title in ['Total\nCustomers', 'New\nCustomers', 'Repeat\nCustomers']) {
      final label = find.text(title);
      final tile = find.ancestor(of: label, matching: find.byType(Material)).first;
      expect(tester.getCenter(label).dx, closeTo(tester.getCenter(tile).dx, 0.5));
      expect(tester.widget<Text>(label).textAlign, TextAlign.center);
    }
    await tester.drag(
      find.byKey(const ValueKey('owner-report-body-4')),
      const Offset(0, -280),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Jennifer').hitTestable());
    await tester.pumpAndSettle();

    final invoice = find.text('Invoice #6380');
    final invoiceRow = find.ancestor(of: invoice, matching: find.byType(ListTile));
    final amount = find.descendant(of: invoiceRow, matching: find.text(r'$100.00'));
    final invoiceFontSize = DefaultTextStyle.of(tester.element(invoice)).style.fontSize;
    final amountFontSize = DefaultTextStyle.of(tester.element(amount)).style.fontSize;
    expect(invoiceFontSize, greaterThan(0));
    expect(amountFontSize, invoiceFontSize);
    expect(find.textContaining('Profit margin: 60.0%'), findsOneWidget);
    expect(find.text('Average profit\nper job'), findsNothing);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    await tab(tester, 'Overview');
    final quickView = OwnerReportsScreen.prepareQuickView(
      reports.snapshot,
      const [
        OwnerReportMetric.averageJobProfit,
        OwnerReportMetric.jobProfitMargin,
        OwnerReportMetric.net,
        OwnerReportMetric.sales,
        OwnerReportMetric.income,
        OwnerReportMetric.expenses,
      ],
      ReportPeriod(DateTime(2026, 11), DateTime(2026, 11, 30)),
    );
    expect(quickView.tiles, hasLength(4));
    expect(quickView.tiles[0].value, r'$60.00');
    expect(quickView.tiles[1].value, '60.0%');

    final averageProfit = find.byKey(const ValueKey('overview-report-tile-4'));
    final jobMargin = find.byKey(const ValueKey('overview-report-tile-5'));
    expect(find.descendant(of: averageProfit, matching: find.text(r'$60.00')),
      findsOneWidget);
    expect(find.descendant(of: jobMargin, matching: find.text('60.0%')),
      findsOneWidget);
    await tester.ensureVisible(averageProfit);
    await tester.tap(averageProfit);
    await tester.pumpAndSettle();
    expect(find.textContaining('1 of 1 linked jobs included'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.drag(
      find.byKey(const ValueKey('owner-report-body-0')),
      const Offset(0, 500),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Previous period'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(jobMargin);
    await tester.tap(jobMargin);
    await tester.pumpAndSettle();
    expect(find.textContaining('0 of 0 linked jobs included'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    for (final tile in [averageProfit, jobMargin]) {
      expect(find.descendant(of: tile, matching: find.text('Not recorded')),
        findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('financial shows monthly cash totals and the daily net average on a narrow phone', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({'owner_reports_overview_v1:shop':
      '{"preset":"custom","start":"2026-10-01","end":"2026-11-30"}'});
    reports.snapshot.transactions.addAll([
      {'id': 'oct-income', 'direction': 'income', 'amount': 100, 'transaction_date': '2026-10-15'},
      {'id': 'oct-expense', 'direction': 'expense', 'amount': 8, 'transaction_date': '2026-10-15'},
    ]);
    await open(tester);
    await tab(tester, 'Financial');
    expect(find.text('Cash Flow'), findsOneWidget);
    expect(find.text('Nov 2026'), findsOneWidget);
    expect(find.text('Oct 2026'), findsOneWidget);
    expect(find.text(r'$150.00'), findsOneWidget);
    expect(find.text(r'$75.00'), findsOneWidget);
    expect(find.text(r'$122.00'), findsOneWidget);
    expect(find.text('Average daily net profit'), findsOneWidget);
    expect(find.text(r'$2.00'), findsOneWidget);
    for (final label in [
      'Friday Closeout', 'Job Profitability', 'Year-End Reports',
      'View Overview', 'Payroll payment reports',
    ]) {
      expect(find.text(label), findsNothing);
    }
    await tester.tap(find.text('Custom: Oct 1 – Nov 30, 2026'));
    await tester.pumpAndSettle();
    expect(find.text('Report period'), findsOneWidget);
    expect(find.text('Last 3 Months'), findsOneWidget);
    expect(find.text('Custom Dates'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Previous period'));
    await tester.pumpAndSettle();
    expect(find.text('Nov 2026'), findsNothing);
    expect(find.text(r'$150.00'), findsNothing);
    expect(find.text('Cash Flow'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the job profit tile explains excluded jobs at phone width', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    reports.snapshot = OwnerReportData(
      business: 'shop',
      invoices: [
        {...fixture().invoices.single, 'job_id': 'missing-job'},
        {...fixture().invoices.single, 'id': 'historical-invoice',
          'job_id': 'historical-job', 'document_date': '2026-11-06',
          'total_amount': 150, 'tax_amount': 0, 'lines': [
            {'id': 'labor', 'name': 'Labor', 'quantity': 1, 'unit_price': 150},
          ]},
      ],
      transactions: [], jobs: [{'id': 'historical-job'}], expenses: [], labor: [],
    );
    await open(tester);
    final profitTile = find.byKey(const ValueKey('overview-report-tile-4'));
    await tester.ensureVisible(profitTile);
    await tester.tap(profitTile);
    await tester.pumpAndSettle();
    expect(find.textContaining('1 of 2 linked jobs included'), findsOneWidget);
    expect(find.textContaining('1 of the included jobs use estimated labor costs.'), findsOneWidget);
    await tester.ensureVisible(find.text('Review 1 excluded job'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review 1 excluded job'));
    await tester.pumpAndSettle();
    expect(find.text('Jobs excluded from profit'), findsOneWidget);
    expect(find.text('The linked job record is unavailable.'), findsOneWidget);
    expect(find.text('Invoice #6380'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Owner can open an estimate with suggested labor hours at phone width', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    reports.snapshot = OwnerReportData(
      business: 'shop',
      invoices: [
        {...fixture().invoices.single, 'job_id': 'job', 'document_date': '2026-11-20',
          'lines': [
            {'id': 'labor', 'name': 'Labor', 'description': 'Owner repair',
              'quantity': 2.5, 'unit_price': 150},
          ]},
      ],
      transactions: [], jobs: [{'id': 'job'}], expenses: [], labor: [],
    );
    await open(tester);
    final profitTile = find.byKey(const ValueKey('overview-report-tile-4'));
    await tester.ensureVisible(profitTile);
    await tester.tap(profitTile);
    await tester.pumpAndSettle();
    final manage = find.text('Estimate my labor');
    await tester.ensureVisible(manage);
    await tester.pumpAndSettle();
    await tester.tap(manage);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Invoice #6380'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Owner repair'));
    await tester.pumpAndSettle();
    expect(find.text('2.5'), findsOneWidget);
    expect(find.text(r'Estimated cost $100.00'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('customer and item searches use actual local results', (tester) async {
    await open(tester); await tab(tester,'Customers');
    expect(find.text('Jennifer'),findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('report-customer-search')),'no such person');
    await tester.pumpAndSettle(); expect(find.text('Jennifer'),findsNothing);
    await tab(tester,'Items');
    expect(tester.widget<TextField>(find.byKey(const ValueKey('report-item-search'))).controller!.text,isEmpty);
    expect(find.text('Water pump'),findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('report-item-search')),'no such part');
    await tester.pumpAndSettle(); expect(find.text('Water pump'),findsNothing);
    await tab(tester,'Customers');
    expect(tester.widget<TextField>(find.byKey(const ValueKey('report-customer-search'))).controller!.text,'no such person');
    expect(find.text('Jennifer'),findsNothing);
    await tester.enterText(find.byKey(const ValueKey('report-customer-search')),'');
    await tester.pumpAndSettle(); expect(find.text('Jennifer'),findsOneWidget);
    await tab(tester,'Items');
    expect(tester.widget<TextField>(find.byKey(const ValueKey('report-item-search'))).controller!.text,'no such part');
    expect(find.text('Water pump'),findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  for (final width in [320.0,375.0,800.0]) {
    testWidgets('reports fit a $width pixel viewport', (tester) async {
      tester.view.physicalSize=Size(width,900);tester.view.devicePixelRatio=1;
      addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
      await open(tester);
      final tile = find.byKey(const ValueKey('overview-report-tile-0'));
      for (final text in ['Income Received', r'$50.00', 'By payment date']) {
        final label = find.descendant(of: tile, matching: find.text(text));
        expect(tester.getCenter(label).dx, closeTo(tester.getCenter(tile).dx, 0.5));
      }
      final edit = find.byKey(const ValueKey('edit-overview-report-tile-0'));
      expect(tester.getCenter(edit).dx, greaterThan(tester.getCenter(tile).dx));
      await tester.tap(find.byKey(const ValueKey('edit-overview-report-tile-0')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('choose-report-projected')));
      await tester.tap(find.byKey(const ValueKey('choose-report-projected')));
      await tester.pumpAndSettle();
      expect(tester.takeException(),isNull);
      await tab(tester,'Customers');
      for (final prefix in ['Total', 'New', 'Repeat']) {
        final label = find.text('$prefix\nCustomers');
        expect(label, findsOneWidget);
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: label, matching: find.byType(RichText)),
        );
        expect(paragraph.didExceedMaxLines, isFalse);
        final lines = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: prefix.length + 1, extentOffset: prefix.length + 10),
        );
        expect(lines, hasLength(1));
      }
      expect(tester.takeException(),isNull);
      await tab(tester,'Items');expect(tester.takeException(),isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('period selection is visible, stays selected and does not reload local records', (tester) async {
    await open(tester);
    final reads = reports.reads;
    await tester.tap(find.byKey(const ValueKey('report-date-range')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('report-period-lastMonth')));
    await tester.pump();
    expect(find.textContaining('Last Month:'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(reports.reads, reads);
    await tester.tap(find.byKey(const ValueKey('report-date-range')));
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(find.byKey(const ValueKey('report-period-lastMonth'))).selected, isTrue);
    await tester.tap(find.byKey(const ValueKey('report-period-30days')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Last 30 Days:'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect((jsonDecode(prefs.getString('owner_reports_overview_v1:shop')!) as Map)['preset'], '30days');
    expect(reports.reads, reads);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'Sales Register sorts all invoice statuses by date in either direction',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(340, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Map<String, dynamic> invoice(String number, String date, int paid) => {
        'id': number,
        'kind': 'invoice',
        'document_number': number,
        'document_date': date,
        'total_amount': 100,
        'tax_amount': 0,
        'paid_amount': paid,
      };
      Widget register() => MaterialApp(
          home: OwnerReportTransactionsScreen(
            businessId: 'shop',
            isOwner: true,
            restoreSavedView: true,
            period: ReportPeriod(
              DateTime(2026),
              DateTime(2026, 12, 31),
              preset: 'thisYear',
            ),
            data: OwnerReportData(
              business: 'shop',
              invoices: [
                invoice('6010', '2026-01-02', 0),
                invoice('6100', '2026-06-12', 100),
                invoice('6200', '2026-12-04', 50),
                invoice('1226', '2011-09-28', 0),
                invoice('6300', '2027-01-01', 100),
              ],
              transactions: [],
              jobs: [],
              expenses: [],
              labor: [],
            ),
          ),
      );
      await tester.pumpWidget(register());
      await tester.pumpAndSettle();

      double rowY(String invoice) => tester.getTopLeft(find.text(invoice)).dy;
      expect(rowY('#6010'), lessThan(rowY('#6100')));
      expect(rowY('#6100'), lessThan(rowY('#6200')));
      expect(find.text('#6300'), findsNothing);

      await tester.tap(find.byTooltip('Sort by date · Oldest first'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Newest first'));
      await tester.pumpAndSettle();
      expect(rowY('#6200'), lessThan(rowY('#6100')));
      expect(rowY('#6100'), lessThan(rowY('#6010')));
      expect(find.text('This Year'), findsOneWidget);
      expect(find.text('#6300'), findsNothing);

      await tester.tap(find.byTooltip('Sort by date · Newest first'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Oldest first'));
      await tester.pumpAndSettle();
      expect(rowY('#6010'), lessThan(rowY('#6200')));

      await tester.tap(find.byTooltip('Sort by date · Oldest first'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Newest first'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('report-transaction-basis')));
      await tester.pumpAndSettle();
      expect(find.text('Show in Sales Register'), findsOneWidget);
      final selected = tester.widget<ListTile>(find.widgetWithText(ListTile, 'Sales register'));
      expect(selected.selected, isTrue);
      expect(find.byTooltip('Close register menu'), findsOneWidget);
      await tester.tap(find.text('Unpaid / Needs Review').last);
      await tester.pumpAndSettle();
      expect(rowY('#6200'), lessThan(rowY('#6010')));
      expect(find.text('#1226'), findsNothing);
      expect(find.text('#6100'), findsNothing);
      expect(find.text('#6300'), findsNothing);
      expect(find.byTooltip('Sort by date · Newest first'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.pumpWidget(register());
      await tester.pumpAndSettle();
      expect(find.text('Unpaid / Needs Review'), findsWidgets);
      expect(rowY('#6200'), lessThan(rowY('#6010')));
      expect(find.text('#6100'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('report-transaction-basis')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sales register').last);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Sort by date · Newest first'), findsOneWidget);
      expect(rowY('#6200'), lessThan(rowY('#6010')));
      expect(tester.takeException(), isNull);
    },
  );
  for (final width in [320.0, 400.0]) {
    testWidgets('transaction totals are available without horizontal scrolling at $width pixels', (tester) async {
      tester.view.physicalSize = Size(width, 950); tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize); addTearDown(tester.view.resetDevicePixelRatio);
      reports.snapshot.transactions.add({
        'id': 'other-income',
        'direction': 'income',
        'amount': 12.50,
        'transaction_date': '2026-11-20',
      });
      await open(tester);
      await tester.ensureVisible(find.byKey(const ValueKey('view-period-transactions')));
      await tester.tap(find.byKey(const ValueKey('view-period-transactions')));
      await tester.pumpAndSettle();
      expect(find.text('#6380'), findsOneWidget);
      expect(find.text('Jennifer'), findsOneWidget);
      expect(find.text('Sales Register'), findsOneWidget);
      expect(find.text('Amount'), findsOneWidget);
      expect(find.text('Paid'), findsOneWidget);
      expect(find.text('Balance'), findsOneWidget);
      expect(find.text(r'$108.00'), findsOneWidget);
      expect(find.text('Total paid'), findsOneWidget);
      expect(find.text('Balance due'), findsOneWidget);
      expect(find.text(r'$50.00'), findsNWidgets(2));
      expect(find.text(r'$58.00'), findsNWidgets(2));
      expect(find.byKey(const ValueKey('installed-dock')), findsOneWidget);

      Finder total(String value) => find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text(value),
      );
      await tester.tap(find.text('View totals'));
      await tester.pumpAndSettle();
      expect(total('Register totals'), findsOneWidget);
      expect(total('Total paid'), findsOneWidget);
      expect(total(r'$108.00'), findsOneWidget);
      expect(tester.widget<Text>(total(r'$50.00')).style?.color, BriskersColors.tabGreen);
      expect(tester.widget<Text>(total(r'$58.00')).style?.color, BriskersColors.destructive);
      await tester.tap(total('Outstanding balance'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Invoices with balance due'), findsOneWidget);
      final invoice = find.widgetWithText(ListTile, '#6380 · Jennifer');
      expect(invoice.hitTestable(), findsOneWidget);
      expect(find.descendant(of: invoice, matching: find.text(r'$58.00')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('report-transaction-basis')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sales register').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('View invoices with a balance due'));
      await tester.pumpAndSettle();
      expect(invoice.hitTestable(), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('report-transaction-basis')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Unpaid / Needs Review').last);
      await tester.pumpAndSettle();
      expect(find.text('Invoices listed'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('Balance due'), findsOneWidget);
      await tester.tap(find.text('View totals'));
      await tester.pumpAndSettle();
      expect(total('Tax billed'), findsOneWidget);
      expect(total(r'$108.00'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('report-transaction-basis')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Payments received').last);
      await tester.pumpAndSettle();
      expect(find.text('Verified income'), findsOneWidget);
      expect(find.text(r'$62.50'), findsOneWidget);
      expect(find.text('Payments to review'), findsOneWidget);
      expect(find.text('Verified'), findsNWidgets(2));
      await tester.tap(find.text('View totals'));
      await tester.pumpAndSettle();
      expect(total('Payments received totals'), findsOneWidget);
      expect(total('Tax collected'), findsOneWidget);
      expect(total('Not recorded'), findsNWidgets(2));
      expect(total('Some payments in this period lack a verifiable tax breakdown.'), findsOneWidget);
      expect(tester.widget<Text>(total(r'$62.50')).style?.color, BriskersColors.tabGreen);
      expect(tester.widget<Text>(total(r'$58.00')).style?.color, BriskersColors.destructive);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('owner guard does not read data for other roles', (tester) async {
    await open(tester,owner:false);
    expect(find.text('Owner access is required.'),findsOneWidget);
    expect(reports.reads,0);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('capture the actual approved report widgets at phone size', (tester) async {
    tester.view.physicalSize=const Size(400,950);tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(loadHandoffFonts);
    final boundary=GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key:boundary,child:MaterialApp(debugShowCheckedModeBanner:false,
      theme:ThemeData(fontFamily:'Roboto'),home:OwnerReportsScreen(businessId:'shop',isOwner:true,repository:reports))));
    await tester.pumpAndSettle();
    expect(
      tester.renderObject<RenderParagraph>(find.text('Owner Reports')).didExceedMaxLines,
      isFalse,
    );
    Future<void> capture(String name) async {
      await tester.runAsync(() async {
        final image=await (boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio:2);
        final bytes=await image.toByteData(format:ui.ImageByteFormat.png);
        final file=File('build/payroll-qa/owner-reports-$name.png');
        await file.parent.create(recursive:true);await file.writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }
    await capture('overview');
    await tester.tap(find.byKey(const ValueKey('profile-tab-Financial')));
    await tester.pumpAndSettle();
    await capture('financial');
    await tester.tap(find.byKey(const ValueKey('profile-tab-Overview')));
    await tester.pumpAndSettle();
    final chartViewport = find.byWidgetPredicate(
      (widget) => widget is SingleChildScrollView &&
          widget.scrollDirection == Axis.horizontal && widget.reverse,
    );
    await tester.ensureVisible(chartViewport);
    await tester.pumpAndSettle();
    final chart = tester.getRect(find.byKey(const ValueKey('owner-report-chart')));
    final viewport = tester.getRect(chartViewport);
    // The plot contains a year of history, with the latest six months visible.
    expect(chart.width, closeTo(viewport.width * 2, 0.01));
    expect(chart.right, closeTo(viewport.right, 0.01));
    final lastMonthWidth = viewport.width / 6;
    await tester.tapAt(Offset(chart.right - lastMonthWidth / 4, chart.top + 20));
    await tester.pumpAndSettle();
    expect(find.text(r'Nov 26 · Net Profit: $30.00'),findsOneWidget);
    await tab(tester,'Customers');await capture('customers');
    await tab(tester,'Items');await capture('items');
    await tab(tester,'Overview');
    final transactions = find.byKey(const ValueKey('view-period-transactions'));
    await tester.ensureVisible(transactions);
    await tester.tap(transactions);
    await tester.pumpAndSettle();
    await capture('sales-register');
    for (final (label, name) in [
      ('Payments received', 'payments-received'),
      ('Unpaid / Needs Review', 'unpaid-review'),
    ]) {
      await tester.tap(find.byKey(const ValueKey('report-transaction-basis')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
      await capture(name);
    }
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('manual and saved-data refreshes wait for scrolling and merge', (tester) async {
    await open(tester);
    final initial = reports.reads;
    await tester.pump(const Duration(seconds: 12));
    expect(reports.reads, initial);

    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable).last);
    final position = scrollable.position;
    final context = scrollable.context;
    ScrollStartNotification(metrics: position, context: context).dispatch(context);
    reports.updates.add(null);
    reports.updates.add(null);
    await tester.tap(find.byTooltip('Refresh local reports'));
    await tester.pump(const Duration(seconds: 3));
    expect(reports.reads, initial);

    ScrollEndNotification(metrics: position, context: context).dispatch(context);
    await tester.pumpAndSettle();
    expect(reports.reads, initial + 1);
    await tester.pump(const Duration(seconds: 6));
    expect(reports.reads, initial + 1);

    reports.updates.add(null);
    await tester.pumpAndSettle();
    expect(reports.reads, initial + 2);
    await tester.pumpWidget(const SizedBox());
    reports.updates.add(null);
    await tester.pump();
    expect(reports.reads, initial + 2);
  });

  testWidgets('a refresh that finishes during scrolling keeps the old results', (tester) async {
    await open(tester);
    await tab(tester, 'Customers');
    expect(find.text('Jennifer'), findsOneWidget);
    final next = Completer<OwnerReportData>();
    reports.nextRead = next;
    await tester.tap(find.byTooltip('Refresh local reports'));
    await tester.pump();
    expect(reports.nextRead, isNull);

    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable).last);
    final position = scrollable.position;
    final context = scrollable.context;
    ScrollStartNotification(metrics: position, context: context).dispatch(context);
    final newer = fixture();
    newer.invoices.single['customer_name'] = 'Updated customer';
    next.complete(newer);
    await tester.pumpAndSettle();
    expect(find.text('Jennifer'), findsOneWidget);
    expect(find.text('Updated customer'), findsNothing);

    ScrollEndNotification(metrics: position, context: context).dispatch(context);
    await tester.pumpAndSettle();
    expect(find.text('Updated customer'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
