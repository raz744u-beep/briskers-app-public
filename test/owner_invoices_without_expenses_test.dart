import 'package:briskers_app/core/briskers_colors.dart';
import 'package:briskers_app/widgets/briskers_section_card.dart';
import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/core/owner_report_models.dart';
import 'package:briskers_app/services/owner_report_preferences.dart';
import 'package:briskers_app/local/briskers_local_database.dart'
    show BriskersLocalDatabase;
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/documents_screen.dart';
import 'package:briskers_app/screens/home_screen.dart';
import 'package:briskers_app/screens/jobs/job_document_screen.dart';
import 'package:briskers_app/services/local_financial_cache.dart';
import 'package:briskers_app/services/local_document_detail_cache.dart';
import 'package:briskers_app/services/local_catalog_repository.dart';
import 'package:briskers_app/services/catalog_sync_service.dart';
import 'package:briskers_app/services/local_job_work_date.dart';
import 'package:briskers_app/services/local_owner_reports.dart';
import 'package:briskers_app/services/local_payroll_repository.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CountingDashboardReports extends LocalOwnerReports {
  _CountingDashboardReports(BriskersLocalDatabase database)
      : super(database: database);

  int reads = 0;

  @override
  Future<OwnerReportData> load(String business, {required bool isOwner}) async {
    reads++;
    return OwnerReportData(
      business: business, invoices: [], transactions: [], jobs: [],
      expenses: [], labor: [],
    );
  }
}

void main() {
  testWidgets('Home merges dashboard refreshes and pauses them offstage', (
    tester,
  ) async {
    final (db, _) = await _offlineShop(tester);
    final reports = _CountingDashboardReports(db);
    final state = ValueNotifier((visible: false, token: 0));
    addTearDown(state.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ValueListenableBuilder(
          valueListenable: state,
          builder: (context, page, _) => TickerMode(
            enabled: page.visible,
            child: HomeScreen(
              businessId: 'shop',
              roleCode: 'owner',
              jobsCount: 0,
              attentionRefreshToken: page.token,
              dashboardReports: reports,
              onCustomersTap: () {},
              onAppointmentsTap: () {},
              onJobsTap: () {},
              onInvoicesTap: () {},
              onMoreTap: () {},
            ),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(seconds: 1));
    expect(reports.reads, 0);
    state.value = (visible: true, token: 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    state.value = (visible: true, token: 2);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 349));
    expect(reports.reads, 0);
    await tester.pump(const Duration(milliseconds: 2));
    expect(reports.reads, 1);
    state.value = (visible: false, token: 3);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(reports.reads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });


  testWidgets('returning to clean offline Home does not reload financial reports', (tester) async {
    final (db, _) = await _offlineShop(tester);
    final reports = _CountingDashboardReports(db);
    final page = ValueNotifier((visible: true, entry: 0));
    addTearDown(page.dispose);
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ValueListenableBuilder(
          valueListenable: page,
          builder: (context, current, _) => TickerMode(
            enabled: current.visible,
            child: HomeScreen(
              businessId: 'shop',
              roleCode: 'owner',
              jobsCount: 0,
              homeEntryToken: current.entry,
              dashboardReports: reports,
              onCustomersTap: () {},
              onAppointmentsTap: () {},
              onJobsTap: () {},
              onInvoicesTap: () {},
              onMoreTap: () {},
            ),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 351));
    expect(reports.reads, 1);
    page.value = (visible: false, entry: 0);
    await tester.pump();
    page.value = (visible: true, entry: 1);
    await tester.pump();

    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable).first);
    final context = scrollable.context;
    final position = scrollable.position;
    ScrollStartNotification(metrics: position, context: context).dispatch(context);
    await tester.pump(const Duration(seconds: 1));
    expect(reports.reads, 1);

    ScrollEndNotification(metrics: position, context: context).dispatch(context);
    await tester.pump(const Duration(milliseconds: 351));
    expect(reports.reads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Shop Activity aligns task rows at phone widths', (tester) async {
    final (db, _) = await _offlineShop(tester);
    final counts = ValueNotifier<DashboardTaskCounts?>((
      serviceOpen: 7,
      serviceInProgress: 2,
      generalOpen: 0,
      generalInProgress: 0,
      overdue: 1,
    ));
    addTearDown(counts.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeScreen(
            businessId: 'shop',
            roleCode: 'owner',
            jobsCount: 6,
            dashboardReports: _CountingDashboardReports(db),
            dashboardTasks: counts,
            onCustomersTap: () {},
            onAppointmentsTap: () {},
            onJobsTap: () {},
            onInvoicesTap: () {},
            onMoreTap: () {},
          ),
        ),
      ),
    );

    for (final width in [400.0, 320.0]) {
      await tester.binding.setSurfaceSize(Size(width, 820));
      await tester.pump();
      final active = find.text('Active jobs');
      final service = find.text('Service Tasks');
      final general = find.text('General Tasks');
      Finder avatarFor(Finder label) => find.descendant(
        of: find.ancestor(of: label, matching: find.byType(ListTile)).first,
        matching: find.byType(CircleAvatar),
      );

      for (final label in [service, general]) {
        expect(tester.getTopLeft(label).dx, tester.getTopLeft(active).dx);
        expect(
          tester.getCenter(avatarFor(label)).dx,
          tester.getCenter(avatarFor(active)).dx,
        );
      }
      expect(find.widgetWithText(TextButton, '7 Open'), findsOneWidget);
      expect(find.widgetWithText(TextButton, '2 In Progress'), findsOneWidget);
      expect(find.widgetWithText(TextButton, '0 Open'), findsOneWidget);
      expect(find.widgetWithText(TextButton, '0 In Progress'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('Owner opens Items and Expenses separately from the review card', (
    tester,
  ) async {
    final (db, cache) = await _offlineShop(tester);
    await tester.binding.setSurfaceSize(const Size(360, 800));
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await _saveInvoice(db, 'review', 'J-10', '1010', 'Review customer');
      await _saveInvoice(
        db,
        'with-job',
        'J-11',
        '1011',
        'Job expense customer',
      );
      await _saveInvoice(
        db,
        'with-invoice',
        'J-12',
        '1012',
        'Invoice expense customer',
      );
      await _saveInvoice(
        db,
        'with-pending',
        'J-13',
        '1013',
        'Pending expense customer',
      );
      await _saveInvoice(
        db,
        'voided',
        'J-14',
        '1014',
        'Voided customer',
        status: 'void',
      );
      await _saveInvoice(db, 'labor', 'J-15', '1015', 'Labor only',
        lines: [{'name': 'Labor', 'line_kind': 'labor'}]);
      await _saveInvoice(db, 'oil-change', 'J-16', '1016', 'Oil change only',
        lines: [{'name': 'Engine oil'}, {'name': 'Oil filter'}]);
      await _saveInvoice(db, 'brake-flush', 'J-17', '1017', 'Brake flush only',
        lines: [{'name': 'Brake Flush', 'line_kind': 'item'}]);
      await cache.saveLinkedExpenses('shop', [
        {
          'allocation_id': 'a1',
          'transaction_id': 't1',
          'job_id': 'job-with-job',
        },
        {
          'allocation_id': 'a2',
          'transaction_id': 't2',
          'document_id': 'with-invoice',
        },
        {
          'allocation_id': 'a3',
          'transaction_id': 't3',
          'document_id': 'review',
          'status': 'void',
        },
      ]);
      await cache.saveTransactions('shop', [
        {
          'id': 'pending',
          'direction': 'expense',
          'document_id': 'with-pending',
          'sync_state': 'pending',
        },
        {'id': 'income', 'direction': 'income', 'document_id': 'review'},
      ]);
    });
    var websiteRequestsOpened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeScreen(
            businessId: 'shop',
            roleCode: 'owner',
            jobsCount: 4,
            appointmentsCount: 3,
            websiteAppointmentCount: 1,
            onWebsiteAppointmentsTap: () => websiteRequestsOpened++,
            estimatesOpenCount: 261,
            invoicesOpenCount: 2,
            estimatesNavigationBar: const SizedBox(height: 64),
            onCustomersTap: () {},
            onAppointmentsTap: () {},
            onJobsTap: () {},
            onInvoicesTap: () {},
            onMoreTap: () {},
          ),
        ),
      ),
    );
    final attention = find.widgetWithText(BriskersSectionCard, 'Needs Attention');
    expect(attention, findsOneWidget);
    expect(tester.widget<BriskersSectionCard>(attention).action, isNull);
    expect(find.text('View All'), findsNothing);
    final reviewBadges = find.byKey(const ValueKey('dashboard-review-badge'));
    final attentionBadges = find.descendant(of: attention, matching: reviewBadges);
    expect(attentionBadges, findsNWidgets(4));
    final clearBadge = find.ancestor(
      of: find.descendant(of: attention, matching: find.byIcon(Icons.check)).first,
      matching: attentionBadges,
    );
    expect(tester.getSize(clearBadge), const Size.square(28));
    final clearShape = tester.widget<Container>(clearBadge).decoration as BoxDecoration;
    expect(clearShape.shape, BoxShape.circle);
    expect(clearShape.color, Color.alphaBlend(
      BriskersColors.invoices.withValues(alpha: .34), BriskersColors.surface,
    ));
    await tester.tap(find.text('Requests'));
    expect(websiteRequestsOpened, 1);

    final entry = find.widgetWithText(ListTile, 'Review Missing Expenses');
    await tester.scrollUntilVisible(
      entry,
      160,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Menu'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('Open estimates'), findsNothing);
    final missingCount = find.descendant(of: entry, matching: find.text('1'));
    await _waitFor(tester, missingCount);
    for (final (label, count) in [
      ('Active jobs', '4'), ('Appointments today', '3'), ('Open invoices', '2'),
    ]) {
      final tile = find.widgetWithText(ListTile, label);
      final number = find.descendant(of: tile, matching: find.text(count));
      final labelStyle = tester.widget<Text>(find.text(label)).style;
      expect(tester.widget<Text>(number).style, labelStyle);
      expect(tester.getSize(number).height, greaterThan(0));
    }
    final missingBadge = find.descendant(of: entry, matching: reviewBadges);
    expect(tester.getSize(missingBadge), const Size.square(28));
    final dueShape = tester.widget<Container>(missingBadge).decoration as BoxDecoration;
    expect(dueShape.shape, BoxShape.circle);
    expect(dueShape.color, BriskersColors.destructive);
    expect(tester.widget<Text>(missingCount).style?.color, Colors.white);
    final paymentTile = find.widgetWithText(ListTile, 'Reconcile payments');
    final paymentBadge = find.descendant(of: paymentTile, matching: reviewBadges);
    expect(tester.getSize(paymentBadge), const Size.square(28));
    final sectionHeadings = [
      ('Owner Dashboard', BriskersColors.blueHeader),
      ('Needs Attention', BriskersColors.ownerAttentionHeader),
      ('Shop Activity', BriskersColors.ownerActivityHeader),
      ('Financial Review', BriskersColors.ownerFinanceHeader),
    ];
    await tester.fling(find.byType(ListView).first, const Offset(0, 1000), 2000);
    await tester.pumpAndSettle();
    expect(find.byWidgetPredicate((widget) =>
      widget is Image &&
      widget.image is AssetImage &&
      (widget.image as AssetImage).assetName == 'assets/briskers_header_logo.png',
    ), findsOneWidget);
    for (final (title, gradient) in sectionHeadings) {
      final card = find.widgetWithText(BriskersSectionCard, title);
      await tester.scrollUntilVisible(card, 100,
        scrollable: find.byType(Scrollable).first);
      expect(tester.widget<BriskersSectionCard>(card).headerGradient, gradient);
    }
    expect(tester.takeException(), isNull);
    await tester.runAsync(() async {
      const preferences = OwnerReportPreferences('shop');
      await preferences.saveTiles([
        OwnerReportMetric.billedGross,
        OwnerReportMetric.expenses,
        OwnerReportMetric.net,
        OwnerReportMetric.openJobs,
        OwnerReportMetric.averageJobProfit,
        OwnerReportMetric.jobProfitMargin,
      ]);
      await preferences.savePeriod(
        ReportPeriod(DateTime(2026, 1, 1), DateTime(2026, 12, 7)),
      );
    });
    final quickView = find.widgetWithText(TextButton, 'Quick View');
    await tester.ensureVisible(quickView);
    await tester.pumpAndSettle();
    final quickViewStyle = tester.widget<TextButton>(quickView).style!;
    expect(quickViewStyle.foregroundColor?.resolve({}),
      BriskersColors.ownerDashboardLink);
    expect(quickViewStyle.textStyle?.resolve({})?.fontWeight, FontWeight.w700);
    await tester.tap(quickView);
    await _waitFor(tester, find.text('Invoiced Total'));
    await tester.pumpAndSettle();
    final overlay = find.byType(Dialog);
    final loadingSpinner = find.descendant(
      of: overlay, matching: find.byType(CircularProgressIndicator),
    );
    expect(loadingSpinner, findsNothing);
    expect(find.descendant(of: overlay, matching: find.byType(GridView)),
        findsOneWidget);
    for (final label in ['Invoiced Total', 'Total Expenses', 'Net Profit', 'Open Jobs']) {
      expect(find.descendant(of: overlay, matching: find.text(label)), findsOneWidget);
    }
    expect(find.descendant(of: overlay, matching: find.text('Average Profit per Job')), findsNothing);
    expect(find.descendant(of: overlay, matching: find.text('Job Profit Margin')), findsNothing);
    expect(find.text('Jan 1, 2026 – Dec 7, 2026'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Close Quick View'));
    await tester.pumpAndSettle();
    expect(overlay, findsNothing);
    // A second tap paints the saved tiles on the first frame.
    await tester.tap(quickView);
    await tester.pump();
    expect(find.descendant(of: overlay, matching: find.text('Invoiced Total')),
      findsOneWidget);
    expect(loadingSpinner, findsNothing);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close Quick View'));
    await tester.pumpAndSettle();
    final reviewLabel = find.text('Review Missing Expenses');
    // The unauthenticated fixture can show a startup recurring-expense notice.
    // Dismiss it before exercising the actual dashboard tap below it.
    ScaffoldMessenger.of(tester.element(reviewLabel)).clearSnackBars();
    await Scrollable.ensureVisible(tester.element(reviewLabel), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(reviewLabel);
    final review = find.text('Review customer');
    await _waitFor(tester, review);
    await tester.pumpAndSettle();
    final invoiceNumber = find.text('#1010');
    expect(invoiceNumber, findsOneWidget);
    expect(find.text('Battery'), findsOneWidget);
    expect(find.text('Labor only'), findsNothing);
    expect(find.text('Oil change only'), findsNothing);
    expect(find.text('Brake flush only'), findsNothing);
    expect(find.textContaining('Job expense customer'), findsNothing);
    expect(find.textContaining('Invoice expense customer'), findsNothing);
    expect(find.textContaining('Pending expense customer'), findsNothing);
    expect(find.textContaining('Voided customer'), findsNothing);
    expect(find.textContaining('Linked expense history saved'), findsOneWidget);
    final invoiceRow = find.byKey(const ValueKey('expense-review-open-review'));
    final addExpense = find.widgetWithText(FilledButton, 'Add expense');
    final dismiss = find.widgetWithText(OutlinedButton, 'Dismiss');
    final header = tester.getRect(invoiceRow);
    final expenseButton = tester.getRect(addExpense);
    expect(header.height, greaterThanOrEqualTo(48));
    expect(expenseButton.top - header.bottom, greaterThanOrEqualTo(10));
    expect(expenseButton.left, greaterThan(tester.getRect(invoiceNumber).right));
    final dismissButton = tester.getRect(dismiss);
    expect(expenseButton.left >= dismissButton.right ||
        expenseButton.top >= dismissButton.bottom, isTrue);
    await tester.tapAt(Offset(expenseButton.center.dx, header.bottom + 5));
    await tester.pump();
    expect(find.byType(JobDocumentScreen), findsNothing);
    await tester.tap(invoiceNumber);
    await _waitFor(tester, find.byType(JobDocumentScreen));
    expect(tester.widget<JobDocumentScreen>(
      find.byType(JobDocumentScreen),
    ).initialTab, 'items');
    final item = find.descendant(
      of: find.byType(JobDocumentScreen), matching: find.text('Battery'),
    );
    await _waitFor(tester, item);
    await tester.longPress(item);
    await tester.pumpAndSettle();
    final heading = tester.widget<Text>(find.text('Item actions'));
    expect(heading.style?.color, BriskersColors.invoices);
    final delete = find.text('Delete item');
    expect(delete.hitTestable(), findsOneWidget);
    expect(tester.widget<Text>(delete).style?.color, BriskersColors.destructive);
    expect(find.text('Move up'), findsOneWidget);
    expect(find.text('Move down'), findsOneWidget);
    expect(find.text('Add before'), findsOneWidget);
    await tester.tap(find.text('Add after'));
    await tester.pumpAndSettle();
    expect(find.text('Add custom line'), findsOneWidget);
    Navigator.of(tester.element(find.text('Add custom line'))).pop();
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(JobDocumentScreen))).pop();
    await tester.pumpAndSettle();
    await _waitFor(tester, review);
    await tester.tap(addExpense);
    await _waitFor(tester, find.byType(JobDocumentScreen));
    final invoice = tester.widget<JobDocumentScreen>(
      find.byType(JobDocumentScreen),
    );
    expect(invoice.documentId, 'review');
    expect(invoice.initialTab, 'expenses');

    // Simulate saving a linked expense while the invoice is open.
    await tester.runAsync(
      () => cache.saveTransactionDetail('shop', 'new-expense', {
        'id': 'new-expense',
        'direction': 'expense',
        'document_id': 'review',
        'sync_state': 'pending',
      }),
    );
    final back = find.descendant(
      of: find.byType(JobDocumentScreen),
      matching: find.byTooltip('Back'),
    );
    await _waitFor(tester, back);
    await tester.pumpAndSettle();
    await tester.tap(back);
    await tester.pumpAndSettle();
    await _waitFor(
      tester,
      find.text('No missing expense suggestions match these filters.'),
    );
    expect(find.byKey(const ValueKey('expense-review-review')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('catalog opt-out and invoice dismissal are independent', (tester) async {
    final (db, cache) = await _offlineShop(tester);
    final catalog = LocalCatalogRepository(database: db);
    await tester.runAsync(() async {
      await CatalogSyncService(repository: catalog).queueSave('shop',
        itemId: 'part', name: 'Brake Fluid', itemType: 'non_inventory',
        sellingPrice: 20, cost: 10, taxable: false, active: true);
      await CatalogSyncService(repository: catalog).queueSave('shop',
        itemId: 'flush', name: 'Brake Flush', itemType: 'service',
        sellingPrice: 120, cost: 20, taxable: false, active: true);
      await _saveInvoice(db, 'linked', 'J-27', '2027', 'Linked part',
        lines: [{'name': 'DOT 4 fluid', 'item_id': 'part'}]);
      await _saveInvoice(db, 'legacy', 'J-28', '2028', 'Legacy part',
        lines: [{'name': 'Brake Fluid'}]);
      await _saveInvoice(db, 'bundled', 'J-29', '2029', 'Bundled service',
        lines: [{'name': 'Brake Flush', 'item_id': 'flush', 'line_kind': 'fee'}]);
      await cache.saveLinkedExpenses('shop', []);
    });
    Future<void> open() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(const MaterialApp(home: DocumentsScreen(
        businessId: 'shop', kind: 'invoice', roleCode: 'owner',
        isOwner: true, withoutExpenses: true,
      )));
    }
    await open();
    final linked = find.byKey(const ValueKey('expense-review-linked'));
    final legacy = find.byKey(const ValueKey('expense-review-legacy'));
    final bundled = find.byKey(const ValueKey('expense-review-bundled'));
    await _waitFor(tester, linked);
    expect(legacy, findsOneWidget);
    expect(bundled, findsOneWidget);
    await tester.tap(find.descendant(of: linked, matching: find.text('Dismiss')));
    await tester.pumpAndSettle();
    expect(linked, findsNothing);
    expect(legacy, findsOneWidget);
    expect(await tester.runAsync(() => catalog.expenseRemindersOff('shop')), isEmpty);

    await tester.runAsync(() => catalog.saveExpenseReminder('shop', 'flush', false));
    await open();
    await _waitFor(tester, legacy);
    expect(bundled, findsNothing);

    await tester.runAsync(() => catalog.saveExpenseReminder('shop', 'part', false));
    await open();
    await _waitFor(tester, find.text('No missing expense suggestions match these filters.'));
    expect(legacy, findsNothing);
    await tester.runAsync(() => catalog.saveExpenseReminder('shop', 'part', true));
    await open();
    await _waitFor(tester, legacy);
    expect(linked, findsNothing);
  });

  testWidgets(
    'offline list labels missing expense coverage and still shows saved invoices',
    (tester) async {
      final (db, _) = await _offlineShop(tester);
      await tester.runAsync(
        () => _saveInvoice(db, 'unverified', 'J-20', '2020', 'Saved customer'),
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: DocumentsScreen(
            businessId: 'shop',
            kind: 'invoice',
            roleCode: 'owner',
            isOwner: true,
            withoutExpenses: true,
          ),
        ),
      );
      await _waitFor(tester, find.text('Saved customer'));
      expect(
        find.textContaining('Linked expense history may be incomplete'),
        findsOneWidget,
      );
      expect(find.textContaining('Linked expense history saved'), findsNothing);
      await tester.tap(find.text('Dismiss'));
      await _waitFor(tester, find.text('No missing expense suggestions match these filters.'));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.pumpWidget(const MaterialApp(home: DocumentsScreen(
        businessId: 'shop', kind: 'invoice', roleCode: 'owner',
        isOwner: true, withoutExpenses: true,
      )));
      await _waitFor(tester, find.text('No missing expense suggestions match these filters.'));
      expect(find.text('Saved customer'), findsNothing);
    },
  );

  testWidgets(
    'expense review defaults to 30 shop calendar days and can be widened',
    (tester) async {
      final (db, _) = await _offlineShop(tester);
      await tester.binding.setSurfaceSize(const Size(360, 800));
      final today = LocalJobWorkDate.today();
      await tester.runAsync(() async {
        await _saveInvoice(db, 'recent', 'J-20', '2020', 'Recent');
        await _saveInvoice(
          db,
          'boundary',
          'J-21',
          '2021',
          'Boundary',
          date: DateUtils.addDaysToDate(today, -29),
        );
        await _saveInvoice(
          db,
          'previous',
          'J-22',
          '2022',
          'Previous',
          date: DateUtils.addDaysToDate(today, -30),
        );
        await _saveInvoice(
          db,
          'historic',
          'J-23',
          '2023',
          'Historic',
          date: DateUtils.addDaysToDate(today, -120),
        );
        await _saveInvoice(
          db,
          'future',
          'J-24',
          '2024',
          'Future',
          date: DateUtils.addDaysToDate(today, 1),
        );
      });
      await tester.pumpWidget(
        const MaterialApp(
          home: DocumentsScreen(
            businessId: 'shop',
            kind: 'invoice',
            roleCode: 'owner',
            isOwner: true,
            withoutExpenses: true,
          ),
        ),
      );
      await _waitFor(tester, find.text('Recent'));
      expect(find.text('Last 30 days'), findsOneWidget);
      expect(find.text('Boundary'), findsOneWidget);
      expect(find.text('Previous'), findsNothing);
      expect(find.text('Future'), findsNothing);
      expect(find.text('Total 2'), findsOneWidget);

      Future<void> selectRange(String label) async {
        await tester.tap(find.byType(DropdownButton<String>));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
      }

      await selectRange('Last 60 days');
      await _waitFor(tester, find.text('Previous'));
      expect(find.text('Total 3'), findsOneWidget);
      await selectRange('All Time');
      await _waitFor(tester, find.text('Total 5'));
      await tester.scrollUntilVisible(
        find.text('Historic'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Historic'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'saved expense index respects identity aliases and pending relinks',
    () async {
      final db = BriskersLocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final cache = LocalFinancialCache(database: db);
      await db.customStatement(
        'CREATE TABLE local_document_identity_aliases '
        '(business_id TEXT, alias_id TEXT, canonical_id TEXT)',
      );
      await db.customStatement(
        "INSERT INTO local_document_identity_aliases VALUES "
        "('shop','alias','canonical'),('elsewhere','alias','foreign')",
      );
      await cache.saveLinkedExpenses('shop', [
        {'allocation_id': 'a1', 'transaction_id': 't1', 'document_id': 'alias'},
        {
          'allocation_id': 'a2',
          'transaction_id': 't2',
          'document_id': 'previous',
        },
      ]);
      await cache.saveTransactions('shop', [
        {
          'id': 't2',
          'direction': 'expense',
          'document_id': 'relinked',
          'sync_state': 'pending',
        },
      ]);
      final saved = await cache.savedInvoiceExpenseIndex('shop');
      expect(saved.documentIds, {'alias', 'canonical', 'relinked'});
      expect(saved.snapshotAt, isNotNull);
    },
  );
}

Future<(BriskersLocalDatabase, LocalFinancialCache)> _offlineShop(
  WidgetTester tester,
) async {
  await tester.binding.setSurfaceSize(const Size(390, 820));
  SharedPreferences.setMockInitialValues({});
  final db = BriskersLocalDatabase(NativeDatabase.memory());
  debugUseLocalDatabase(db);
  final mode = BriskersConnectionModeController.instance;
  await mode.setMode(BriskersConnectionMode.offline);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    debugUseLocalDatabase(null);
    await db.close();
    await mode.setMode(BriskersConnectionMode.auto);
    await tester.binding.setSurfaceSize(null);
  });
  return (db, LocalFinancialCache(database: db));
}

Future<void> _saveInvoice(
  BriskersLocalDatabase db,
  String id,
  String jobNumber,
  String invoiceNumber,
  String customer, {
  String status = 'open',
  DateTime? date,
  List<Map<String, dynamic>> lines = const [
    {'id': 'battery', 'name': 'Battery', 'line_kind': 'item', 'position': 1,
      'quantity': 1, 'unit_price': 100},
  ],
}) async {
  await db.customStatement(
    "INSERT INTO local_jobs(id,business_id,access_scope,title,status,job_number,customer_name) "
    "VALUES (?,'shop','owner','Service','open',?,?)",
    ['job-$id', jobNumber, customer],
  );
  await db.customStatement(
    "INSERT INTO local_documents(id,business_id,job_id,kind,document_number,document_date,status,total) "
    "VALUES (?,'shop',?,'invoice',?,?,?,100)",
    [
      id,
      'job-$id',
      invoiceNumber,
      (date ?? LocalJobWorkDate.today()).toIso8601String().split('T').first,
      status,
    ],
  );
  await LocalDocumentDetailCache(database: db).save('shop', id, {
    'id': id, 'business_id': 'shop', 'kind': 'invoice',
    'status': status, 'legacy_read_only': false,
    'document_number': invoiceNumber, 'job_id': 'job-$id',
    'customer_name': customer, 'lines': lines,
  });
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 100; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) return;
  }
  expect(finder, findsOneWidget);
}
