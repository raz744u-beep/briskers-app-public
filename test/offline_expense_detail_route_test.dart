import 'dart:convert';
import 'dart:io';

import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/local/briskers_local_database.dart'
    show BriskersLocalDatabase;
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/expenses/expense_detail_screen.dart';
import 'package:briskers_app/screens/jobs/job_document_screen.dart';
import 'package:briskers_app/services/briskers_api.dart';
import 'package:briskers_app/services/expenseiq_local_photo_sync.dart';
import 'package:briskers_app/services/local_document_detail_cache.dart';
import 'package:briskers_app/services/local_document_sql_store.dart';
import 'package:briskers_app/services/local_financial_cache.dart';
import 'package:briskers_app/services/offline_recurring_repository.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _business = 'synthetic-expense-shop';
const _transaction = 'synthetic-expense-1';

Map<String, dynamic> _summary() => {
  'id': _transaction,
  'job_id': 'synthetic-job-1',
  'direction': 'expense',
  'counterparty': 'Synthetic parts supplier',
  'amount': 12.34,
  'transaction_date': '2026-01-02',
  'remarks': 'Summary-only description',
};

Map<String, dynamic> _fullDetail() => {
  ..._summary(),
  'amount': 45.67,
  'date': '2026-01-03',
  'remarks': 'Saved full detail',
  'editable': true,
  'deletable': true,
  // A synthetic attachment without a storage key never downloads a real file.
  'attachments': [
    {'attachment_id': 'synthetic-receipt-1'},
  ],
};

class _Api extends BriskersApi {
  _Api({this.onlineDetail});
  final Map<String, dynamic>? onlineDetail;
  int detailCalls = 0;
  int permissionCalls = 0;

  @override
  Future<Map<String, dynamic>> transactionDetail(
    String businessId,
    String transactionId,
  ) async {
    detailCalls++;
    expect((businessId, transactionId), (_business, _transaction));
    if (onlineDetail == null) throw StateError('Unexpected network request');
    return Map<String, dynamic>.from(onlineDetail!);
  }

  @override
  Future<List<String>> myPermissions(String businessId) async {
    permissionCalls++;
    expect(businessId, _business);
    if (onlineDetail == null) throw StateError('Unexpected network request');
    return ['records.delete'];
  }
}

class _Cache extends LocalFinancialCache {
  _Cache(BriskersLocalDatabase database, {this.detail})
    : super(database: database);

  Map<String, dynamic>? detail;
  Map<String, dynamic>? persisted;
  int reads = 0;

  @override
  Future<Map<String, dynamic>?> loadTransactionDetail(
    String businessId,
    String transactionId,
  ) async {
    reads++;
    expect((businessId, transactionId), (_business, _transaction));
    return detail;
  }

  @override
  Future<void> saveTransactionDetail(
    String businessId,
    String transactionId,
    Map<String, dynamic> value,
  ) async {
    expect((businessId, transactionId), (_business, _transaction));
    persisted = Map<String, dynamic>.from(value);
  }
}

class _Photos extends ExpenseIqLocalPhotoSync {
  _Photos(BriskersLocalDatabase database) : super(database: database);

  @override
  Future<Map<String, dynamic>?> localForExpense(
    String businessId,
    String transactionId,
  ) async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late BriskersLocalDatabase database;

  setUp(() async {
    // The only database available to these doubles is a fresh in-memory DB.
    database = BriskersLocalDatabase(NativeDatabase.memory());
    SharedPreferences.setMockInitialValues({});
    await BriskersConnectionModeController.instance.setMode(
      BriskersConnectionMode.offline,
    );
  });

  tearDown(() async {
    await database.close();
    await BriskersConnectionModeController.instance.setMode(
      BriskersConnectionMode.auto,
    );
  });

  Future<void> open(
    WidgetTester tester, {
    required _Api api,
    required _Cache cache,
    Map<String, dynamic>? summary,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ExpenseDetailScreen(
          businessId: _business,
          transactionId: _transaction,
          roleCode: 'office',
          canDeleteTransaction: true,
          cachedDetail: summary,
          api: api,
          financialCache: cache,
          localPhotoSync: _Photos(database),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  testWidgets('both invoice links open the saved document ID offline', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    debugUseLocalDatabase(database);
    addTearDown(() => debugUseLocalDatabase(null));
    final sqliteWritesEnabled = LocalDocumentDetailCache.sqliteWritesEnabled;
    LocalDocumentDetailCache.sqliteWritesEnabled = true;
    addTearDown(() {
      LocalDocumentDetailCache.sqliteWritesEnabled = sqliteWritesEnabled;
    });
    const invoiceId = 'synthetic-linked-invoice';
    await tester.runAsync(() => LocalDocumentSqlStore.write(
      database,
      LocalDocumentDetailCache.key(_business, invoiceId),
      jsonEncode({
        'id': invoiceId,
        'business_id': _business,
        'kind': 'invoice',
        'document_number': '1234',
        'status': 'issued',
        'customer_name': 'Synthetic invoice customer',
        'total_amount': 100,
        'paid_amount': 0,
        'lines': <Object>[],
      }),
    ));
    final detail = {
      ..._fullDetail(),
      'document_id': invoiceId,
      'document_number': '1234',
    };
    final api = _Api();
    await open(tester, api: api, cache: _Cache(database, detail: detail));

    for (final label in ['Invoice #1234', '1234']) {
      final link = find.text(label);
      await tester.ensureVisible(link);
      await tester.tap(link);
      await tester.pumpAndSettle();
      for (var frame = 0;
          frame < 20 && find.text('Synthetic invoice customer').evaluate().isEmpty;
          frame++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Synthetic invoice customer'), findsOneWidget);
      final invoice = find.byType(JobDocumentScreen);
      final route = tester.widget<JobDocumentScreen>(invoice);
      expect(route.documentId, invoiceId);
      expect(route.businessId, _business);
      expect(route.roleCode, 'office');
      expect(route.isOwner, isFalse);
      Navigator.of(tester.element(invoice)).pop();
      await tester.pumpAndSettle();
      expect(find.byType(ExpenseDetailScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    expect(api.detailCalls + api.permissionCalls, 0);
  });

  testWidgets('offline detail opens from disk without a route summary', (
    tester,
  ) async {
    final api = _Api();
    final cache = _Cache(database, detail: _fullDetail());
    await open(tester, api: api, cache: cache);
    expect(find.text('Saved full detail'), findsOneWidget);
    expect(find.text('-\$45.67'), findsOneWidget);
    expect(find.byTooltip('View receipt'), findsOneWidget);
    expect(cache.reads, 1);
    expect(api.detailCalls + api.permissionCalls, 0);
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    expect(find.text('Edit transaction'), findsOneWidget);
    expect(find.text('Delete transaction'), findsNothing);
  });

  testWidgets('offline linked summary opens read-only without cached detail', (
    tester,
  ) async {
    final api = _Api();
    final cache = _Cache(database);
    final summary = _summary();
    await open(tester, api: api, cache: cache, summary: summary);
    expect(find.text('Synthetic parts supplier'), findsOneWidget);
    expect(find.text('Summary-only description'), findsOneWidget);
    expect(find.text('-\$12.34'), findsOneWidget);
    expect(find.text('2026-01-02'), findsOneWidget);
    expect(find.byType(PopupMenuButton<String>), findsNothing);
    expect(find.text('No receipt photos attached.'), findsOneWidget);
    expect(summary.containsKey('editable'), isFalse);
    expect(cache.persisted, isNull);
    expect(api.detailCalls + api.permissionCalls, 0);
  });

  testWidgets('offline saved full detail takes priority over route summary', (
    tester,
  ) async {
    final api = _Api();
    await open(
      tester,
      api: api,
      cache: _Cache(database, detail: _fullDetail()),
      summary: _summary(),
    );
    expect(find.text('Saved full detail'), findsOneWidget);
    expect(find.text('Summary-only description'), findsNothing);
    expect(find.text('2026-01-03'), findsOneWidget);
    expect(find.byTooltip('View receipt'), findsOneWidget);
    expect(api.detailCalls + api.permissionCalls, 0);
  });

  testWidgets('missing offline expense gives a usable explanation', (
    tester,
  ) async {
    final api = _Api();
    await open(tester, api: api, cache: _Cache(database));
    expect(
      find.textContaining('This expense has not been cached on this device.'),
      findsOneWidget,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(api.detailCalls + api.permissionCalls, 0);
  });

  testWidgets('online route refreshes authoritative detail and permissions', (
    tester,
  ) async {
    await BriskersConnectionModeController.instance.setMode(
      BriskersConnectionMode.online,
    );
    final server = {
      ..._fullDetail(),
      'remarks': 'Authoritative online description',
      'amount': 78.90,
    };
    final api = _Api(onlineDetail: server);
    final cache = _Cache(database, detail: _fullDetail());
    // Online Job routes must omit their list summary. The source-level route
    // guard below protects this contract; this test exercises its actual load.
    await open(tester, api: api, cache: cache);
    expect(api.detailCalls, 1);
    expect(api.permissionCalls, 1);
    expect(cache.reads, 1,
        reason: 'Auto/online routes hydrate saved detail while authoritative reads run');
    expect(cache.persisted, server);
    expect(find.text('Authoritative online description'), findsOneWidget);
    expect(find.text('Saved full detail'), findsNothing);
    expect(find.text('-\$78.90'), findsOneWidget);
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    expect(find.text('Delete transaction'), findsOneWidget);
  });

  for (final withSummary in [true, false]) {
    testWidgets('recurring detail stays local and editable (summary: $withSummary)',
        (tester) async {
      await BriskersConnectionModeController.instance.setMode(
        BriskersConnectionMode.online,
      );
      final saved = {..._fullDetail(), 'recurring_engine_owned': true};
      final api = _Api(onlineDetail: {
        ..._fullDetail(),
        'remarks': 'Stale server expense',
      });
      final cache = _Cache(database, detail: saved);
      await open(tester, api: api, cache: cache,
          summary: withSummary ? saved : null);
      expect(find.text('Saved full detail'), findsOneWidget);
      expect(find.text('Stale server expense'), findsNothing);
      expect(find.byType(PopupMenuButton<String>), findsOneWidget);
      await tester.tap(find.byType(PopupMenuButton<String>)); await tester.pumpAndSettle();
      expect(find.text('Edit transaction'),findsOneWidget);
      expect(find.text('Delete transaction'),findsNothing);
      expect(api.permissionCalls, 0);
      expect(cache.persisted, isNull);
      expect(cache.reads, 1);
      if (withSummary) expect(api.detailCalls, 0);
    });
  }

  testWidgets('Owner schedules a posted expense offline and sees it after reopening', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _Api();
    final cache = LocalFinancialCache(database: database);
    final repo = OfflineRecurringRepository(
      database: database,
      businessId: _business,
      userId: 'owner',
      currentUserId: () => 'owner',
      canRead: () => true,
      canWrite: () => true,
      projectOccurrence: (_, _, _) async => fail('Scheduling must not post an expense'),
    );
    final today = DateTime.now();
    final original = DateTime(today.year, today.month - 2, 21);
    final expectedNext = DateTime(
      today.year,
      today.day <= 21 ? today.month : today.month + 1,
      21,
    );
    final expectedDate = OfflineRecurringRepository.dateText(expectedNext);
    final source = {
      'id': _transaction,
      'business_id': _business,
      'direction': 'expense',
      'status': 'posted',
      'account_id': 'account',
      'category_id': 'software',
      'counterparty_id': 'vendor',
      'counterparty': 'Example Software',
      'amount': 1200,
      'date': OfflineRecurringRepository.dateText(original),
      'remarks': 'Subscription',
      'attachments': <dynamic>[],
    };
    await tester.runAsync(() => cache.saveTransactionDetail(_business, _transaction, source));

    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(finder, findsOneWidget);
      await tester.pumpAndSettle();
    }

    Future<void> openSavedExpense(Finder ready) async {
      await tester.pumpWidget(MaterialApp(
        home: ExpenseDetailScreen(
          businessId: _business,
          transactionId: _transaction,
          canDeleteTransaction: true,
          financialCache: cache,
          localPhotoSync: _Photos(database),
          recurringRepository: repo,
          api: api,
        ),
      ));
      await waitFor(ready);
    }

    final makeRecurring = find.text('Make recurring');
    await openSavedExpense(makeRecurring);
    await tester.ensureVisible(makeRecurring);
    await tester.pumpAndSettle();
    await tester.tap(makeRecurring);
    final start = find.text('Start repeating');
    await waitFor(start);
    expect(
      find.text('${expectedNext.month}/21/${expectedNext.year}'),
      findsOneWidget,
    );
    await tester.tap(start);
    final next = find.textContaining(RegExp('^Monthly · .*$expectedDate'));
    await waitFor(next);
    expect(makeRecurring, findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await openSavedExpense(next);
    await tester.ensureVisible(find.text('Change'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Change'));
    final stop = find.text('Stop repeating');
    await waitFor(stop);
    await tester.tap(stop);
    await waitFor(find.text('Stopped'));
    expect(find.text('Resume'), findsOneWidget);
    final state = await tester.runAsync(() async => (
      await repo.rules(),
      await repo.occurrences(),
      await cache.loadTransactionDetail(_business, _transaction),
    ));
    expect(state!.$1.single['source_transaction_id'], _transaction);
    expect(state.$1.single['next_date'], expectedDate);
    expect(state.$1.single['amount_minor'], 120000);
    expect(state.$1.single['is_repeating'], isFalse);
    expect(state.$2, isEmpty);
    expect(state.$3, source);
    expect(api.detailCalls + api.permissionCalls, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test(
    'Job and invoice routes pass safe visible previews in Auto and Offline',
    () async {
      final job = await File('lib/screens/jobs/job_detail_screen.dart')
          .readAsString();
      final route = job.substring(
        job.indexOf('Future<void> _openExpense('),
        job.indexOf('Future<void> _editJobExpense('),
      );
      expect(route, contains('cachedDetail: cached,'));

      final invoice = await File('lib/screens/jobs/job_document_screen.dart')
          .readAsString();
      expect(invoice, contains('cachedDetail: Map<String, dynamic>.from(item)'));
      expect(invoice,
          contains('cachedDetail: Map<String, dynamic>.from(expense)'));

      final mainExpenses = await File('lib/screens/expenses_screen.dart')
          .readAsString();
      expect(mainExpenses,
          contains('cachedDetail: Map<String, dynamic>.from(transaction)'));

      final detail = await File('lib/screens/expenses/expense_detail_screen.dart')
          .readAsString();
      expect(detail, contains("..['editable'] = false"));
      expect(detail, contains("..['deletable'] = false"));
    },
  );
}
