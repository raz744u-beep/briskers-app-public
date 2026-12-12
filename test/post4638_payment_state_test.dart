import 'dart:convert';
import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:briskers_app/core/briskers_colors.dart';
import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/core/briskers_i18n.dart';
import 'package:briskers_app/core/estimate_list_description.dart';
import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/jobs/job_document_screen.dart';
import 'package:briskers_app/services/local_document_detail_cache.dart';
import 'package:briskers_app/services/invoice_payment_feed.dart';
import 'package:briskers_app/services/invoice_closing_preferences.dart';
import 'package:briskers_app/services/offline_invoice_finalization.dart';

Map<String,dynamic> fixture(String id,List<num> amounts) => {
  'id':id,'kind':'invoice','document_number':id,'job_id':'job-$id',
  'document_date':'2026-11-12','status':'issued','row_version':1,
  'customer_name':'Fixture $id','vehicle':'2016 Mercedes E350',
  'total_amount':amounts.fold<num>(0,(a,b)=>a+b),'paid_amount':0,
  'pending_payment':amounts.fold<num>(0,(a,b)=>a+b),
  'payments':[for(var i=0;i<amounts.length;i++) {
    'id':'original-$id-$i','operation_id':'receipt-$id-$i','state':'pending',
    'amount':amounts[i],'payment_method_id':'card','payment_method_name':'Credit card',
    'payment_date':'2026-11-12','pending_sync':true,
  }],
  'lines':[{'id':'line-$id','line_kind':'labor','name':'Labor','description':'Replace front air struts','quantity':3.6,'unit_price':100,'total_amount':360}],
};
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late BriskersLocalDatabase db;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await BriskersConnectionModeController.instance.setMode(BriskersConnectionMode.offline);
    dir=await Directory.systemTemp.createTemp('post4638-');
    db=BriskersLocalDatabase(NativeDatabase(File('${dir.path}/db.sqlite')));
    debugUseLocalDatabase(db);
    await LocalDocumentDetailCache.initialize(db);
  });
  tearDown(() async {
    debugUseLocalDatabase(null);
    await db.close(); await dir.delete(recursive:true);
    LocalDocumentDetailCache.sqliteWritesEnabled=false;
  });
  test('saved alias recognizes same finalization, survives restart, and preserves all original receipts',() async {
    final cache=LocalDocumentDetailCache(database:db);
    for(final e in {'6359':<num>[3000,4882.11],'6368':<num>[521.31],'6357':<num>[1637.62]}.entries) {
      final saved=fixture(e.key,e.value);
      await cache.save('shop',e.key,saved);
      final service=OfflineInvoiceFinalization(database:db);
      await service.save('shop',[e.key],isOwner:true,close:false);
      await service.save('shop',[e.key],isOwner:true,close:false);
      expect(await service.stateForDetail('shop','local-invoice-${e.key}',{...saved,'_server_document_id':e.key}),'pending');
      expect(await service.stateForDetail('other',e.key,saved),isNull);
      expect(jsonEncode((await cache.loadReadOnly('shop',e.key))!['payments']),jsonEncode(saved['payments']));
    }
    final before=(await db.customSelect('SELECT * FROM invoice_finalization_intents_v1 ORDER BY invoice_id').get()).map((r)=>r.data).toList();
    expect(before,hasLength(3));
    await db.close(); db=BriskersLocalDatabase(NativeDatabase(File('${dir.path}/db.sqlite'))); debugUseLocalDatabase(db);
    expect((await db.customSelect('SELECT * FROM invoice_finalization_intents_v1 ORDER BY invoice_id').get()).map((r)=>r.data).toList(),before);
    expect(await OfflineInvoiceFinalization(database:db).stateForDetail('shop','6359',fixture('6359',[3000,4882.11])),'pending');
  });
  test('confirmed receipts mixed with new receipts cannot create a duplicate request',() async {
    final service=OfflineInvoiceFinalization(database:db);
    final cache=LocalDocumentDetailCache(database:db);
    final original=fixture('6368',[521.31]);
    await cache.save('shop','6368',original);
    await service.save('shop',['6368'],isOwner:true,close:false);
    await db.customStatement("UPDATE invoice_finalization_intents_v1 SET state='confirmed'");
    final before=(await db.customSelect('SELECT * FROM invoice_finalization_intents_v1').getSingle()).data;
    final mixed=fixture('6368',[521.31,50]);
    await cache.save('shop','6368',mixed);
    expect(await service.stateForDetail('shop','6368',mixed),'review');
    await expectLater(service.save('shop',['6368'],isOwner:true,close:false),throwsStateError);
    expect((await db.customSelect('SELECT * FROM invoice_finalization_intents_v1').getSingle()).data,before);
    expect(jsonEncode((await cache.loadReadOnly('shop','6368'))!['payments']),jsonEncode(mixed['payments']));
  });
  test('description retains meaningful title and description equal to title',() {
    expect(estimateListDescription({'kind':'invoice','title':'Replace thermostat','description':'Replace thermostat'}),'Replace thermostat');
    expect(estimateListDescription({'title':'Invoice #6372'},detail:{'lines':[{'name':'Labor','description':'Replace thermostat'}]}),'Replace thermostat');
    expect(estimateListDescription({'title':'Invoice #6372'}),'');
  });
  testWidgets('owner can mark a closed balance uncollectible without changing payment', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final cache = LocalDocumentDetailCache(database: db);
    final saved = {
      ...fixture('6191', [164.62]),
      'status': 'closed', 'legacy_read_only': true, 'total_amount': 3096.05,
      'paid_amount': 164.62, 'pending_payment': 0,
      'payments': [
        {'id': 'check', 'state': 'posted', 'amount': 164.62,
         'payment_method_name': 'Check', 'payment_date': '2026-10-08'},
      ],
    };
    await cache.save('shop', '6191', saved);
    await tester.pumpWidget(const MaterialApp(home: JobDocumentScreen(
      businessId: 'shop', documentId: '6191', isOwner: true,
      roleCode: 'owner', initialTab: 'payment',
    )));
    await tester.pumpAndSettle();
    final mark = find.text('Mark Uncollectible');
    final paymentList = find.byWidgetPredicate(
      (widget) => widget is Scrollable && widget.axisDirection == AxisDirection.down,
    ).last;
    await tester.scrollUntilVisible(mark, 80, scrollable: paymentList);
    await tester.tap(mark);
    await tester.pumpAndSettle();
    final confirm = find.widgetWithText(FilledButton, 'Mark Uncollectible');
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(find.text('Uncollectible'), findsOneWidget);
    expect(find.text(r'$2,931.43'), findsOneWidget);
    expect(find.text(r'$0.00'), findsWidgets);
    expect(find.text('Restore to collections'), findsOneWidget);
    expect((await cache.loadReadOnly('shop', '6191'))!['payments'], saved['payments']);
  });

  testWidgets('long invoice notes scroll above the fixed actions on a phone', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final memo = List.generate(20, (index) => 'Saved service note line ${index + 1}.').join('\n');
    await LocalDocumentDetailCache(database: db).save('shop', '6410', {
      ...fixture('6410', [175.60]),
      'legacy_read_only': false,
      'memo': memo,
    });
    await tester.pumpWidget(const MaterialApp(home: JobDocumentScreen(
      businessId: 'shop', documentId: '6410', isOwner: true, roleCode: 'owner',
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Notes'));
    await tester.pumpAndSettle();

    final notes = find.byKey(const PageStorageKey('document-notes'));
    final editor = find.descendant(of: notes, matching: find.byType(TextField));
    final scrollable = find.descendant(of: notes, matching: find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(editor, 90, scrollable: scrollable);
    expect(tester.widget<TextField>(editor).controller!.text, memo);
    expect(tester.getSize(editor).height, greaterThan(320));
    final footer = find.text(tr('notesPdfHelp'));
    await tester.scrollUntilVisible(footer, 120, scrollable: scrollable);
    expect(footer.hitTestable(), findsOneWidget);
    expect(tester.getBottomLeft(footer).dy, lessThan(tester.getTopLeft(find.text(tr('preview'))).dy));
  });

  testWidgets('invoice actions use compact rows and approved colors on a phone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final saved = {
      ...fixture('6405', [175.60]),
      'legacy_read_only': false,
    };
    await LocalDocumentDetailCache(database: db).save('shop', '6405', saved);
    await tester.pumpWidget(const MaterialApp(home: JobDocumentScreen(
      businessId: 'shop', documentId: '6405', isOwner: true, roleCode: 'owner',
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(tr('invoiceActions')));
    await tester.pumpAndSettle();

    final sheet = find.byType(BottomSheet);
    Finder row(String label) => find.descendant(
      of: sheet, matching: find.widgetWithText(ListTile, label),
    );
    final edit = row(tr('editInvoice'));
    final expenses = row(tr('addExpense'));
    final findings = row(tr('vehicleFindings'));
    final delete = row(tr('deleteInvoice'));
    final rows = [edit, expenses, findings, delete];
    for (final finder in rows) {
      expect(finder, findsOneWidget);
      expect(tester.getSize(finder).height, inInclusiveRange(48, 51));
      expect(finder.hitTestable(), findsOneWidget);
    }
    Color? iconColor(Finder finder) {
      final tile = tester.widget<ListTile>(finder);
      return (tile.leading as Icon).color ??
          ListTileTheme.of(tester.element(finder)).iconColor;
    }
    expect(iconColor(edit), BriskersColors.invoices);
    expect(iconColor(expenses), BriskersColors.expenses);
    expect(iconColor(findings), BriskersColors.vehicles);
    expect(iconColor(delete), BriskersColors.destructive);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('closed Miles Out offers the owner reopen confirmation', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final saved = {
      ...fixture('6402', [175.60]),
      'legacy_read_only': false,
      'closed_at': '2026-12-07T20:00:00Z',
      'vehicle_id': 'fixture-vehicle',
      'vehicle_vin': 'SYNTHETIC12345678',
      'vehicle_license_plate': 'TEST123',
      'vehicle_license_state': 'LA',
      'vehicle_color': 'Silver',
      'mileage_schema_version': 2,
      'mileage_out': null,
    };
    await LocalDocumentDetailCache(database: db).save('shop', '6402', saved);
    await tester.pumpWidget(const MaterialApp(home: JobDocumentScreen(
      businessId: 'shop', documentId: '6402', isOwner: true, roleCode: 'owner',
      initialTab: 'payment',
    )));
    await tester.pumpAndSettle();
    final mileage = find.byKey(const ValueKey('invoice-header-mileage'));
    expect(find.text('Miles Out: Not entered'), findsOneWidget);
    final vehicleRows = [
      find.text('2016 Mercedes E350'),
      find.text('VIN: SYNTHETIC12345678'),
      find.text('Color: Silver'),
      find.text('Plate: LA TEST123'),
      mileage,
    ];
    for (var index = 1; index < vehicleRows.length; index++) {
      expect(
        tester.getTopLeft(vehicleRows[index]).dy,
        greaterThan(tester.getTopLeft(vehicleRows[index - 1]).dy),
      );
    }

    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    final menu = find.byType(BottomSheet);
    expect(find.descendant(of: menu, matching: find.text('Send Invoice #6402')),
        findsOneWidget);
    for (final label in [
      'Customer signature',
      'Email',
      'Print PDF',
      'Open in printer / PDF app',
      'Share PDF',
    ]) {
      final tile = find.widgetWithText(ListTile, label);
      expect(tile.hitTestable(), findsOneWidget);
      final badge = tester.widget<ListTile>(tile).leading! as CircleAvatar;
      expect(badge.foregroundColor, BriskersColors.invoices);
    }
    await tester.tap(find.descendant(of: menu, matching: find.byTooltip('Close')));
    await tester.pumpAndSettle();
    expect(menu, findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(mileage);
    await tester.pumpAndSettle();
    expect(find.text(tr('forceReopenInvoiceTitle')), findsOneWidget);
    await tester.tap(find.text(tr('forceReopenCancel')));
    await tester.pumpAndSettle();
    expect(find.text('Closed'), findsWidgets);
    expect(find.text('Miles Out: Not entered'), findsOneWidget);

    await tester.pumpWidget(const MaterialApp(home: JobDocumentScreen(
      key: ValueKey('non-owner'), businessId: 'shop', documentId: '6402',
      isOwner: false, roleCode: 'secretary', initialTab: 'payment',
    )));
    await tester.pumpAndSettle();
    expect(tester.widget<InkWell>(mileage).onTap, isNull);
  });
  testWidgets('Reginald payment tab confirms and posts original Nov 3 cash receipt offline',(tester) async {
    tester.view.physicalSize = const Size(430, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final saved = {
      ...fixture('6357', [1637.63]),
      'job_number': 'J-38',
      'customer_name': 'Reginald Willis',
      'legacy_read_only': true,
      'payments': [
        {
          'id': 'cash-6357',
          'state': 'pending',
          'amount': 1637.63,
          'payment_method_name': 'Cash',
          'entered_at': '2026-11-03 16:30:00',
          'pending_sync': true,
        },
      ],
    };
    await LocalDocumentDetailCache(database: db).save('shop', '6357', saved);
    await const InvoiceClosingPreferences('shop').save(true);
    await tester.pumpWidget(const MaterialApp(home: JobDocumentScreen(
      businessId: 'shop', documentId: '6357', isOwner: true,
      roleCode: 'owner', initialTab: 'payment',
    )));
    await tester.pumpAndSettle();
    final finalize = find.text('Finalize Received Payment');
    await tester.scrollUntilVisible(finalize, 300, scrollable: find.byType(Scrollable).last);
    await Scrollable.ensureVisible(tester.element(finalize), alignment: 0.5);
    await tester.pumpAndSettle();
    expect(finalize.hitTestable(), findsOneWidget);
    await tester.tap(finalize);
    await tester.pumpAndSettle();
    expect(find.text('Finalize received payment?'), findsOneWidget);
    expect(await tester.runAsync(() => InvoicePaymentFeed(database: db).load('shop')), isEmpty);
    await tester.tap(find.text('Finalize Payment'));
    await tester.pumpAndSettle();
    expect(finalize, findsNothing);
    expect(find.text('Awaiting finalization'), findsNothing);
    expect(find.text('Paid'), findsWidgets);
    final receipts = (await tester.runAsync(() => InvoicePaymentFeed(database: db).load('shop')))!;
    expect(receipts.single['receipt_id'], 'cash-6357');
    expect(receipts.single['amount'], 1637.63);
    expect(receipts.single['transaction_date'], '2026-11-03');
  });

  testWidgets('actual offline payment screen posts the saved request and removes the action after reopen',(tester) async {
    tester.view.physicalSize=const Size(430,1100); tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize); addTearDown(tester.view.resetDevicePixelRatio);
    final saved=fixture('6359',[3000,4882.11]);
    await LocalDocumentDetailCache(database:db).save('shop','6359',saved);
    await OfflineInvoiceFinalization(database:db).save('shop',['6359'],isOwner:true,close:false);
    for(var open=0;open<2;open++) {
      await tester.pumpWidget(const MaterialApp(home:JobDocumentScreen(businessId:'shop',documentId:'6359',isOwner:true,roleCode:'owner',initialTab:'payment')));
      await tester.pumpAndSettle();
      expect(find.text('Paid'), findsWidgets);
      expect(find.textContaining('Pending Close'), findsNothing);
      expect(find.text('Finalize Received Payment'), findsNothing);
      expect(find.text('Finalization saved · pending sync'), findsNothing);
      expect(find.text('Awaiting finalization'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink()); await tester.pumpAndSettle();
    }
    expect((await db.customSelect('SELECT * FROM invoice_finalization_intents_v1').get()),hasLength(1));
    expect(jsonEncode((await LocalDocumentDetailCache(database:db).loadReadOnly('shop','6359'))!['payments']),jsonEncode(saved['payments']));
  });
}
