import 'dart:io';

import 'package:briskers_app/local/briskers_local_database.dart' show BriskersLocalDatabase;
import 'package:briskers_app/services/local_financial_cache.dart';
import 'package:briskers_app/services/receipt_scanning_notice.dart';
import 'package:drift/native.dart';
import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/settings/expense_settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('offline payee survives database reopen, partial download and duplicate acknowledgement', () async {
    final dir = await Directory.systemTemp.createTemp('briskers-payees');
    final file = File('${dir.path}/shop.sqlite');
    var db = BriskersLocalDatabase(NativeDatabase(file));
    var cache = LocalFinancialCache(database: db);
    addTearDown(() async { await db.close(); await dir.delete(recursive: true); });
    expect(await cache.loadOptions('shop'), isEmpty);
    await cache.saveOptions('shop', {'counterparties': [{'id': 'old', 'name': 'Existing'}]});
    final row = {'id': 'new', 'name': 'Vendor', 'active': true, 'default_surcharge_percent': 3};
    await cache.saveLocalCounterparty('shop', row);
    await db.close();
    db = BriskersLocalDatabase(NativeDatabase(file));
    cache = LocalFinancialCache(database: db);
    Future<List> people() async => (await cache.loadOptions('shop'))['counterparties'] as List;
    await cache.saveOptions('shop', {'counterparties': []});
    final pending = Map<String, dynamic>.from((await people()).last as Map);
    expect(pending['sync_state'], 'pending');
    expect(await cache.loadOptions('other'), isEmpty);
    await expectLater(cache.saveLocalCounterparty('shop', {...row, 'id': 'collision'}), throwsStateError);
    await cache.saveLocalCounterparty('shop', {...row, 'name': 'Renamed', 'active': false});
    await cache.reconcileCounterparty('shop', pending, () async => 'new');
    final edited = Map<String, dynamic>.from((await people()).last as Map);
    expect(edited['active'], false);
    expect(edited['base']['name'], 'Vendor');
    await cache.reconcileCounterparty('shop', edited, () async => 'new');
    await cache.reconcileCounterparty('shop', edited, () async => 'new');
    expect((await people()).length, 2);
    expect((await people()).last['name'], 'Renamed');
    expect((await people()).last['sync_state'], isNull);
  });

  testWidgets('payee settings can add, search, edit and deactivate in Force Offline', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    debugUseLocalDatabase(db);
    final mode = BriskersConnectionModeController.instance;
    await mode.setMode(BriskersConnectionMode.offline);
    addTearDown(() async { debugUseLocalDatabase(null); await db.close(); await mode.setMode(BriskersConnectionMode.auto); });
    Future<void> waitFor(Finder widget) async {
      for (var i=0;i<100;i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds:10)));
        await tester.pump(const Duration(milliseconds:30));
        if (widget.evaluate().isNotEmpty) return;
      }
      expect(widget,findsWidgets);
    }
    const page = MaterialApp(home: CounterpartiesSettingsScreen(businessId:'shop'));
    await tester.pumpWidget(page);
    await waitFor(find.textContaining('have not been downloaded'));
    await tester.tap(find.text('Payee / payer'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField,'Name'),'Shop fixture');
    await tester.tap(find.widgetWithText(FilledButton,'Save'));
    await waitFor(find.text('Shop fixture'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Shop fixture'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField,'Name'),'New fixture');
    await tester.tap(find.text('Active'));
    await tester.tap(find.widgetWithText(FilledButton,'Save'));
    await waitFor(find.text('New fixture'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(page);
    await waitFor(find.text('New fixture'));
    expect(find.textContaining('Inactive'),findsOneWidget);
    await tester.enterText(find.byType(TextField),'unrelated');
    await tester.pump();
    expect(find.text('New fixture'), findsNothing);
    await tester.enterText(find.byType(TextField),'fixture');
    await tester.pump();
    expect(find.text('New fixture'), findsOneWidget);
    expect(mode.forceOffline,isTrue);
  });

  testWidgets('payee count uses local history and Owner can delete a used payee', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    debugUseLocalDatabase(db);
    final mode = BriskersConnectionModeController.instance;
    SharedPreferences.setMockInitialValues({});
    await mode.setMode(BriskersConnectionMode.offline);
    addTearDown(() async {
      debugUseLocalDatabase(null);
      await db.close();
      await mode.setMode(BriskersConnectionMode.auto);
    });
    final cache = LocalFinancialCache(database: db);
    final options = {
      'counterparties': [
        {'id': 'dealer', 'name': 'Forest Dealer', 'usage_count': 0},
        {'id': 'older', 'name': 'Dealer Forest', 'active': false},
      ],
    };
    await tester.runAsync(() async {
      await cache.saveOptions('shop', options);
      await cache.saveTransactions('shop', [
        {'id': 'linked', 'counterparty_id': 'dealer', 'counterparty': 'Former shop name'},
        {'id': 'linked-other', 'vendor_id': 'older', 'counterparty': 'Forest Dealer'},
        {'id': 'legacy', 'payee_text': ' forest   DEALER '},
        {'id': 'void', 'counterparty_id': 'dealer', 'status': 'voided'},
      ]);
      await cache.saveTransactionDetail('shop', 'linked', {'id': 'linked', 'counterparty_id': 'dealer'});
      await cache.saveTransactionDetail('shop', 'detail-only', {'id': 'detail-only', 'vendor_name': 'Forest Dealer'});
    });
    Future<void> waitFor(Finder widget) async {
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 30));
        if (widget.evaluate().isNotEmpty) return;
      }
      expect(widget, findsOneWidget);
    }
    const page = MaterialApp(home: CounterpartiesSettingsScreen(businessId: 'shop', canDeletePayees: true));
    await tester.pumpWidget(page);
    final original = find.widgetWithText(ListTile, 'Forest Dealer');
    final other = find.widgetWithText(ListTile, 'Dealer Forest');
    await waitFor(original);
    expect(find.descendant(of: original, matching: find.text('3 transactions on this device')), findsOneWidget);
    expect(find.descendant(of: other, matching: find.textContaining('1 transaction on this device')), findsOneWidget);

    final menu = find.descendant(of: original, matching: find.byType(PopupMenuButton<String>));
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete Forest Dealer?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(original, findsOneWidget);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await waitFor(find.text('Forest Dealer deleted on this device.'));
    expect(original, findsNothing);
    expect(other, findsOneWidget);
    await tester.runAsync(() async {
      await cache.saveOptions('shop', options);
      final ledger = await cache.loadTransactions('shop', includeCachedDetails: true);
      expect(ledger.map((row) => row['id']), unorderedEquals(['linked', 'linked-other', 'legacy', 'detail-only']));
      expect(ledger.singleWhere((row) => row['id'] == 'linked')['counterparty_id'], 'dealer');
      final merged = await cache.excludeDeletedPayees('shop', options);
      expect((merged['counterparties'] as List).single['id'], 'older');
    });
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(page);
    await waitFor(other);
    expect(original, findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('deleting during payee sync retains the deletion and permits re-adding the same identity', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final cache = LocalFinancialCache(database: db);
    final row = {'id': 'local-payee', 'name': 'Shop supplies'};
    await cache.saveLocalCounterparty('shop', row);
    final pending = (await cache.loadOptions('shop'))['counterparties'].single as Map<String, dynamic>;
    await cache.reconcileCounterparty('shop', pending, () async {
      await cache.deleteLocalCounterparty('shop', 'local-payee');
      return 'local-payee';
    });
    expect((await cache.loadOptions('shop'))['counterparties'], isEmpty);
    final options = await cache.loadOptions('shop', includeDeletedPayees: true);
    expect(options['counterparties'].single['sync_state'], isNull);
    final restored = await cache.saveLocalCounterparty('shop', {...row, 'id': 'another-id'});
    expect(restored, 'local-payee');
    expect((await cache.loadOptions('shop'))['counterparties'].single['id'], 'local-payee');
  });

  test('scan notice defaults on and can be hidden and restored per shop', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await ReceiptScanningNotice.shown('shop'), true);
    await ReceiptScanningNotice.setShown('shop', false);
    expect(await ReceiptScanningNotice.shown('shop'), false);
    expect(await ReceiptScanningNotice.shown('other'), true);
    await ReceiptScanningNotice.setShown('shop', true);
    expect(await ReceiptScanningNotice.shown('shop'), true);
  });
}
