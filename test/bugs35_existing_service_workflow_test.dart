import 'dart:convert';
import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/services/local_document_detail_cache.dart';
import 'package:briskers_app/services/local_catalog_repository.dart';
import 'package:briskers_app/services/local_owner_authorization.dart';
import 'package:briskers_app/services/local_payroll_repository.dart';
import 'package:briskers_app/services/payroll_lan_identity.dart';
import 'package:briskers_app/services/payroll_owner_lease.dart';
import 'package:briskers_app/services/payroll_owner_lan.dart';
import 'package:briskers_app/screens/payroll/owner_payroll_screen.dart';
import 'package:briskers_app/screens/payroll/payroll_ui_scope.dart';
class _Unused implements OwnerEnrollmentStore {
  @override Future<String?> read() async => null;
  @override Future<void> write(String value) async {}
  @override Future<void> clear() async {}
}
class _NoInternet extends HttpOverrides {
  @override HttpClient createHttpClient(SecurityContext? context) => throw StateError('Assignments must work offline');
}
void main() {
  test('Catalog labor inherits Main Mechanic, preserves overrides and leaves invoice intact', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final payroll = LocalPayrollRepository(db, business: 'shop', owner: true);
    final catalog = LocalCatalogRepository(database: db);
    final documents = LocalDocumentDetailCache(database: db);
    final detail = <String, dynamic>{
      'id': 'flat-invoice', 'kind': 'invoice', 'job_id': 'flat-job', 'total': 175,
      'lines': [
        {'id': 'oil', 'item_id': 'oil-change', 'name': 'Oil Change',
          'line_kind': 'item', 'quantity': 1, 'unit_price': 175},
      ],
    };
    await payroll.prepare();
    await db.customStatement(
      "INSERT INTO local_jobs(id,business_id,access_scope,title,customer_name,status,job_number) "
      "VALUES('flat-job','shop','owner','Oil Change','Test Customer','open','J-90')");
    await db.customStatement(
      "INSERT INTO local_documents(document_date,id,business_id,job_id,kind,document_number) "
      "VALUES('2026-12-03','flat-invoice','shop','flat-job','invoice','6400')");
    await catalog.saveLaborDefault('shop', 'oil-change', 75);
    await documents.save('shop', 'flat-invoice', detail);
    expect(await payroll.work(), isEmpty);

    await payroll.setMainMechanic('flat-job', 'kam', 'Kam');
    final inherited = (await payroll.work()).single;
    expect(inherited['employee_id'], 'kam');
    expect(inherited['estimated_minutes'], 75);
    await payroll.setMainMechanic('flat-job', 'chris', 'Chris');
    final reassigned = (await payroll.work()).singleWhere(
      (row) => row['employee_id'] == 'chris',
    );
    expect(reassigned['estimated_minutes'], 75);
    await payroll.setEstimatedMinutes(reassigned['task_id'] as String, 'chris', 60);
    await catalog.saveLaborDefault('shop', 'oil-change', 0);
    await documents.save('shop', 'flat-invoice', detail);

    final saved = (await payroll.work()).singleWhere(
      (row) => row['employee_id'] == 'chris',
    );
    expect(saved['estimated_minutes'], 60);
    expect(await documents.load('shop', 'flat-invoice'), detail);
  });

  testWidgets('Labor Task assigns existing Oil Change through mechanic and hours UI offline', (tester) async {
    SharedPreferences.setMockInitialValues({'briskers_job_employees_shop':jsonEncode([{'id':'kam','name':'Kam','nickname':'Kam','position':'Mechanic'}])});
    FlutterSecureStorage.setMockInitialValues({});
    await BriskersConnectionModeController.instance.setMode(BriskersConnectionMode.offline);
    final previous=HttpOverrides.current;HttpOverrides.global=_NoInternet();
    final db=BriskersLocalDatabase(NativeDatabase.memory());
    const who=OwnerSessionIdentity('owner','fixture');
    final auth=LocalOwnerAuthorization(store:_Unused(),currentIdentity:()=>who,
      verifyOwner:(_)async=>throw StateError('No cloud'),authenticateDevice:()async=>throw StateError('No extra unlock'),
      verifyLocalOwner:(s)async=>VerifiedOwnerEnrollment(who,s));
    final identity=await PayrollLanIdentity.fromSeed(List.filled(32,3));
    final values=<String,String>{};
    final lease=PayrollOwnerLease(identity:identity,business:'shop',anchor:identity.deviceId,read:(k)async=>values[k],write:(k,v)async{values[k]=v;});
    await lease.migrate(await auth.authorizeSession('shop'));
    final network=PayrollOwnerLan(lease:lease,database:db,actor:'owner',approve:(_)async=>null);
    addTearDown(()async{await network.close();await db.close();LocalDocumentDetailCache.sqliteWritesEnabled=false;HttpOverrides.global=previous;await BriskersConnectionModeController.instance.setMode(BriskersConnectionMode.auto);});
    final repo=LocalPayrollRepository(db,business:'shop',owner:true);
    final detail=<String,dynamic>{'id':'invoice','kind':'invoice','job_id':'job','total':192.06,'paid_amount':192.06,'payments':[{'id':'payment','amount':192.06}], 'lines':[{'id':'oil','name':'Oil Change','line_kind':'item','quantity':1,'unit_price':175}]};
    await tester.runAsync(()async{
      await repo.prepare();await LocalDocumentDetailCache.initialize(db);
      await db.customStatement("INSERT INTO local_jobs(id,business_id,access_scope,title,customer_name,status,job_number,assigned_employee_id,assigned_employee_name) VALUES('job','shop','owner','Marzel Stafford','Marzel Stafford','open','J-50','kam','Kam')");
      await db.customStatement("INSERT INTO local_documents(document_date,id,business_id,job_id,kind,document_number) VALUES('2026-11-11','invoice','shop','job','invoice','6370')");
      await LocalDocumentDetailCache(database:db).save('shop','invoice',detail);
    });
    await tester.pumpWidget(PayrollUiScope(database:db,unlock:auth.authorizeSession,connection:network,debugAllowOwnerView:true,
      child:MaterialApp(home:OwnerPayrollScreen(businessId:'shop',jobId:'job',database:db))));
    Future<void> until(Finder f)async{
      for(var i=0;i<150;i++){
        await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:20)));
        await tester.pump(const Duration(milliseconds:20));
        if(f.evaluate().isNotEmpty)return;
      }
      expect(f,findsWidgets,reason:tester.allWidgets.whereType<Text>().map((w)=>w.data).join(' | '));
    }
    Future<void> click(Finder f)async{await until(f);await tester.ensureVisible(f);await tester.pumpAndSettle();await tester.tap(f);await tester.pumpAndSettle();}
    await click(find.text('Labor Task'));
    await until(find.text('Use saved invoice labor'));
    await click(find.text('Use saved invoice labor'));
    await until(find.text('Choose existing service'));
    expect(find.text('Add Labor Task'),findsNothing);
    await click(find.text('Oil Change'));
    await click(find.text('Continue'));
    await until(find.text('Add mechanic to invoice labor'));
    await click(find.descendant(of:find.byType(AlertDialog),matching:find.text('Kam')));
    await click(find.text('Continue'));
    await until(find.text('Mechanic hours'));
    await tester.enterText(find.byType(TextField),'1.0');
    await click(find.text('Continue'));
    for(var i=0;i<150;i++){
      await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:20)));await tester.pump(const Duration(milliseconds:20));
      final work=await tester.runAsync(()=>repo.work());
      if(work?.firstOrNull?['estimated_minutes']==60)break;
    }
    final work=(await tester.runAsync(()=>repo.work()))!;
    expect(work,hasLength(1));expect(work.single['employee_id'],'kam');expect(work.single['estimated_minutes'],60);
    expect(await tester.runAsync(()=>LocalDocumentDetailCache(database:db).load('shop','invoice')),detail);
    expect(find.textContaining('Oil Change'),findsWidgets);
    // J-50 equivalent: the customer paid, but Kam has not. Direct Done
    // must preserve the allocation and credit exactly one unpaid hour.
    await click(find.text('Oil Change').first);
    await click(find.text('Mark as Done'));
    await until(find.text('Done'));
    var earned=(await tester.runAsync(()=>repo.work()))!.single;
    expect(earned['id'],work.single['id']);
    expect(earned['estimated_minutes'],60);
    expect(earned['actual_minutes'],60);
    expect(earned['remaining_minutes'],60);
    expect(earned['paid_minutes'],0);
    await click(find.text('Edit Task'));
    await until(find.text('Edit Service Task'));
    await tester.enterText(find.byKey(const ValueKey('hours-0')),'1.5');
    await click(find.text('Save Task'));
    for(var i=0;i<100;i++) {
      await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:20)));
      await tester.pump(const Duration(milliseconds:20));
      earned=(await tester.runAsync(()=>repo.work()))!.single;
      if(earned['estimated_minutes']==90) break;
    }
    expect(earned['id'],work.single['id']);
    expect(earned['actual_minutes'],90);
    expect(earned['remaining_minutes'],90);
    expect(earned['paid_minutes'],0);
    expect(await tester.runAsync(()=>LocalDocumentDetailCache(database:db).load('shop','invoice')),detail);
    expect(await tester.runAsync(()=>db.customSelect('SELECT * FROM regular_payroll_payments').get()),isEmpty);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
