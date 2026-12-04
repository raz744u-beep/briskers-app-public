import 'dart:io';
import 'package:briskers_app/services/local_financial_cache.dart';
import 'package:briskers_app/services/offline_financial_write_service.dart';
import 'package:briskers_app/services/job_task_bulk_completion.dart';
import 'package:briskers_app/services/payroll_owner_ledger.dart';
import 'package:briskers_app/services/payroll_lan_peer.dart';
import 'dart:convert';
import 'package:briskers_app/local/briskers_local_database.dart' show BriskersLocalDatabase;
import 'package:briskers_app/services/local_payroll_repository.dart';
import 'package:briskers_app/services/verified_paid_labor.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'explicit In Progress payment is offline, per mechanic, immutable and restart/idempotency safe',
    () async {
      SharedPreferences.setMockInitialValues({});
      final dir = await Directory.systemTemp.createTemp('progress-payroll-');
      final file = File('${dir.path}/shop.sqlite');
      var db = BriskersLocalDatabase(NativeDatabase(file));
      addTearDown(() async {
        await db.close();
        await dir.delete(recursive: true);
      });
      var repo = LocalPayrollRepository(
        db,
        business: 'shop',
        owner: true,
        deviceId: 'owner',
      );
      await repo.prepare();
      await repo.bindPaymentAuthority(
        writerDeviceId: 'owner',
        assertVerifiedPairing: () {},
      );
      await db.customStatement(
        "INSERT INTO local_jobs(id,business_id,access_scope,title,status) VALUES('job','shop','owner','Repair','open')",
      );
      for (final id in ['chris', 'kam']) {
        await db.customStatement(
          "INSERT INTO local_job_assignments(assignment_id,business_id,job_id,employee_id,employee_name) VALUES(?, 'shop','job',?,?)",
          [id, id, id],
        );
        await repo.saveEmployeeCompensation(
          employee: id,
          name: id,
          rate: id == 'chris' ? 4000 : 3500,
          weeklyBase: false,
        );
      }
      await repo.createRecheck(
        operation: 'new-work',
        job: 'job',
        description: 'Replace engine',
        employee: 'chris',
        name: 'Chris',
        rate: 4000,
        estimatedMinutes: 1200,
      );
      var chris = (await repo.work(employee: 'chris')).single;
      final task = chris['task_id'] as String, id = chris['id'] as String;
      await repo.saveTaskSchedule(task, '2026-11-09', '2026-11-13', 'Normal');
      await repo.assignTask(task,'kam','Kam',rate:3500);
    await repo.setEstimatedMinutes(task, 'kam', 300);
      await repo.updateWork(id, 'In Progress', 0, '2026-11-09');
      chris = (await repo.work(employee: 'chris')).single;
      expect(chris['actual_minutes'], 0);
      expect(chris['remaining_minutes'], 1200);
      Future<bool> pay(
        String op,
        List<Map<String, dynamic>> selected,
        int net, {
        String week = '2026-11-09',
      }) => repo.verify(
        operation: op,
        employee: 'chris',
        week: week,
        date: week == '2026-11-09' ? '2026-11-13' : '2026-11-20',
        method: 'Cash',
        selected: selected,
        base: 0,
        hourlyAdjustment: 0,
        adjustmentReason: 'Owner explicitly selected In Progress hours',
        repayment: 0,
        confirmedNet: net,
      );
      await expectLater(
        pay('implicit', [
          {...chris, 'pay_minutes': 480},
        ], 32000),
        throwsStateError,
      );
      final request = [
        {...chris, 'allow_in_progress': true, 'pay_minutes': 480},
      ];
      await repo.savePayrollDraft('chris', '2026-11-09', {id: 8});
      expect(
        (await repo.payrollDraftDetails('chris', '2026-11-09'))!['hours'],
        {id: 8.0},
      );
      expect(await pay('eight-hours', request, 32000), true);
      expect(await pay('eight-hours', request, 32000), false);
      expect(await repo.payrollDraftDetails('chris', '2026-11-09'), isNull);
      // A legacy draft may have survived payment on earlier app builds.
      await db.customStatement(
        'INSERT INTO regular_payroll_drafts_v1 VALUES(?,?,?,?)',
        ['shop', 'chris', '2026-11-09', jsonEncode({
          'hours': {id: 8}, 'adjustment': 12000, 'repayment': 14000,
          'reason': 'Already recorded',
        })],
      );
      expect(await repo.payrollDraftDetails('chris', '2026-11-09'), isNull);
      await repo.savePayrollDraft('chris', '2026-11-09', {id: 1});
      expect(await repo.payrollDraft('chris', '2026-11-09'), {id: 1.0});
      final cache = LocalFinancialCache(database: db);
      await cache.saveOptions('shop', {
        'accounts': [{'id': 'checking', 'name': 'Business Checking - 9858'}],
        'categories': [{'id': 'payroll', 'name': 'Payroll', 'normal_direction': 'expense'}],
      });
      final expenses = OfflineFinancialWriteService(database: db, cache: cache);
      await expenses.materializePendingPayrollExpenses('shop');
      await expenses.materializePendingPayrollExpenses('shop');
      final expense = (await cache.loadTransactions('shop')).single;
      expect(expense['payroll_operation_id'], 'eight-hours');
      expect(expense['account_id'], 'checking');
      expect(expense['category_id'], 'payroll');
      expect(expense['payment_method'], 'Cash');
      expect(expense['amount'], 320);
      expect(expense['transaction_date'], '2026-11-13');
      chris = (await repo.work(employee: 'chris')).single;
      expect(chris['state'], 'In Progress');
      expect(chris['paid_minutes'], 480);
      expect(chris['remaining_minutes'], 720);
      expect(chris['last_paid_week'], '2026-11-09');
      await expectLater(
        pay('fresh-same-week', [
          {...chris, 'allow_in_progress': true, 'pay_minutes': 480},
        ], 32000),
        throwsStateError,
      );
      final paidHistoryBeforeCorrection = jsonEncode(await repo.historyWithWork('chris'));
      await repo.setEstimatedMinutes(task, 'chris', 1560);
      chris = (await repo.work(employee: 'chris')).single;
      expect(chris['estimated_minutes'], 1560);
      expect(chris['paid_minutes'], 480);
      expect(chris['remaining_minutes'], 1080);
      await expectLater(pay('implicit-increase', [{...chris, 'pay_minutes': 1080}], 72000,
        week: '2026-11-16'), throwsStateError);
      expect(chris['actual_minutes'], 0);
      expect(chris['state'], 'In Progress');
      expect(jsonEncode(await repo.historyWithWork('chris')), paidHistoryBeforeCorrection);
      expect(await repo.taskPaymentHistory(task), hasLength(1));
      await expectLater(repo.setEstimatedMinutes(task, 'chris', 479), throwsStateError);
      // Repeating an identical correction neither changes wages nor adds audit.
      await repo.setEstimatedMinutes(task, 'chris', 1560);
      expect((await db.customSelect("SELECT * FROM regular_payroll_audit WHERE event='owner_corrected_planned_hours'").get()), hasLength(1));
      await repo.saveServiceTask(operation: 'editor-plan-correction', task: task, job: 'job',
        description: 'Replace engine', mechanics: [
          {'employee': 'chris', 'previous': 'chris', 'name': 'Chris', 'minutes': 1200},
          {'employee': 'kam', 'previous': 'kam', 'name': 'Kam', 'minutes': 300},
        ], start: '2026-11-09', end: '2026-11-13', priority: 'Normal',
        status: 'In Progress', treatment: 'preserve');
      chris = (await repo.work(employee: 'chris')).single;
      expect(chris['estimated_minutes'], 1200);
      expect(jsonEncode(await repo.historyWithWork('chris')), paidHistoryBeforeCorrection);
      expect(chris['actual_minutes'], 0);
      expect(
        await VerifiedPaidLabor(db).allocations('shop'),
        isNot(contains(id)),
      );
      final kam = (await repo.work(employee: 'kam')).single;
      expect(kam['state'], 'Open', reason: 'Editing Chris planned hours must not start another mechanic');
      expect(kam['paid_minutes'], 0);
      expect(kam['estimated_minutes'], 300);
      final replica=BriskersLocalDatabase(NativeDatabase.memory());
    final mechanic=BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(replica.close);addTearDown(mechanic.close);
    final replicaLedger=PayrollOwnerLedger(replica,'shop');
    final mechanicRepo=LocalPayrollRepository(mechanic,business:'shop',owner:false,pairedEmployee:'chris');
    Future<void> assignment(int revision)async{final saved=(await repo.assignmentSnapshots('chris')).single;await mechanicRepo.applyLanChange(PayrollLanOperation.assignment,{...saved,'assignment_revision':revision},employee:'chris',assertLink:(){});}
    Future<void> receipt(String op,String week,int net)async{await mechanicRepo.applyLanChange(PayrollLanOperation.payment,{'operation':op,'employee':'chris','week':week,'date':week=='2026-11-09'?'2026-11-13':'2026-11-20','method':'Cash','gross':net,'net':net,'repayment':0,'work':[id],'coverage':await repo.recordedCoverage('chris',op)},employee:'chris',assertLink:(){});}
    await replicaLedger.mergeSnapshot(await PayrollOwnerLedger(db,'shop').export(),canonical:true);
    await assignment(1);await receipt('eight-hours','2026-11-09',32000);await receipt('eight-hours','2026-11-09',32000);
    await repo.setEstimatedMinutes(task, 'chris', 1560);
    await replicaLedger.mergeSnapshot(await PayrollOwnerLedger(db,'shop').export(),canonical:true);
    await assignment(2);
    expect((await LocalPayrollRepository(replica,business:'shop',owner:true).work(employee:'chris')).single['estimated_minutes'],1560);
    expect((await mechanic.customSelect('SELECT minutes FROM regular_payroll_estimates').getSingle()).data['minutes'],1560);
    await repo.setEstimatedMinutes(task, 'chris', 1200);
    await replicaLedger.mergeSnapshot(await PayrollOwnerLedger(db,'shop').export(),canonical:true);
    await assignment(3);

    expect((await mechanic.customSelect('SELECT state FROM regular_payroll_portions').getSingle()).data['state'],'In Progress');
    final original = jsonEncode(await repo.historyWithWork('chris'));
      expect((await repo.taskPaymentHistory(task)).single['amount'], 32000);
      expect((await repo.historyWithWork('chris')).single['net'], 32000);
      await expectLater(
        repo.setEstimatedMinutes(task, 'chris', 479),
        throwsStateError,
      );
      await expectLater(pay('stale', request, 32000), throwsStateError);
      await db.close();
      db = BriskersLocalDatabase(NativeDatabase(file));
      repo = LocalPayrollRepository(
        db,
        business: 'shop',
        owner: true,
        deviceId: 'owner',
        assertOwnerGrant: () {},
      );
      expect(await pay('eight-hours', request, 32000), false);
      expect(jsonEncode(await repo.historyWithWork('chris')), original);
      await repo.setEstimatedMinutes(task, 'chris', 1560);
      await assignment(4);
      chris = (await repo.work(employee: 'chris')).single;
      await expectLater(
        pay(
          'too-many',
          [
            {...chris, 'allow_in_progress': true, 'pay_minutes': 1081},
          ],
          72067,
          week: '2026-11-16',
        ),
        throwsStateError,
      );
      final rest = [
        {...chris, 'allow_in_progress': true, 'pay_minutes': 1080},
      ];
      expect(await pay('remaining', rest, 72000, week: '2026-11-16'), true);
      chris = (await repo.work(employee: 'chris')).single;
      expect(chris['state'], 'In Progress');
      expect(chris['paid_minutes'], 1560);
      expect(chris['remaining_minutes'], 0);
      expect(
        await VerifiedPaidLabor(db).allocations('shop'),
        isNot(contains(id)),
      );
      await receipt('remaining','2026-11-16',72000);
    await replicaLedger.mergeSnapshot(await PayrollOwnerLedger(db,'shop').export(),canonical:true);
    final paid = jsonEncode(await repo.historyWithWork('chris'));
      await expectLater(
        db.customStatement(
          'UPDATE local_mechanic_work_credits_v1 '
          'SET actual_minutes=1620,completed=1,revision=revision+1 '
          'WHERE business_id=? AND allocation_id=?',
          ['shop', id],
        ),
        throwsA(predicate<Object>(
          (error) => error.toString().contains('Paid work is immutable'),
        )),
      );
      final bulk=JobTaskBulkCompletion(repo);
    final plan=await bulk.plan('job',DateTime(2026,11,20));
    expect(plan.labor,hasLength(2));
    expect(await bulk.complete(plan,DateTime(2026,11,20)),1);
    expect(await bulk.complete(plan,DateTime(2026,11,20)),0);
      chris = (await repo.work(employee: 'chris')).single;
      expect(chris['state'], 'Done');
      expect(chris['can_edit_planned_hours'], isFalse);
      await expectLater(repo.setEstimatedMinutes(task, 'chris', 1560), throwsStateError);
      expect(chris['paid_minutes'], 1560);
      expect(chris['actual_minutes'], 1560);
      expect(chris['remaining_minutes'], 0);
      expect(jsonEncode(await repo.historyWithWork('chris')), paid);
    await assignment(5);
    await replicaLedger.mergeSnapshot(await PayrollOwnerLedger(db,'shop').export(),canonical:true);
    expect((await mechanic.customSelect('SELECT state FROM regular_payroll_portions').getSingle()).data['state'],'Done');
    expect((await LocalPayrollRepository(replica,business:'shop',owner:true).work(employee:'chris')).single['remaining_minutes'],0);
      await expectLater(
        repo.finishPaidProgress(id, '2026-11-20'),
        throwsStateError,
      );
      expect((await repo.taskPaymentHistory(task)), hasLength(2));

      Future<bool> reverse(String operation) => repo.reversePayment(
        operation: operation, employee: 'chris', actorId: 'owner',
        reason: 'Duplicate recording fixture',
      );
      await expectLater(reverse('eight-hours'), throwsStateError);
      final afterRestart = OfflineFinancialWriteService(database: db);
      await afterRestart.materializePendingPayrollExpenses('shop');
      expect(await LocalFinancialCache(database: db).loadTransactions('shop'), hasLength(2));
      expect(await reverse('remaining'), isTrue);
      expect(await reverse('remaining'), isFalse);
      final reversed = (await repo.historyWithWork('chris'))
          .singleWhere((row) => row['operation_id'] == 'remaining');
      expect(reversed['net'], 72000);
      expect(reversed['reversal_reason'], 'Duplicate recording fixture');
      expect(reversed['work'], hasLength(1));
      expect((await repo.taskPaymentHistory(task)).single['amount'], 32000);
      expect((await repo.work(employee: 'chris')).single['paid_minutes'], 480);
      expect((await repo.work(employee: 'chris')).single['remaining_minutes'], 1080);
      expect(await LocalFinancialCache(database: db).loadTransactions('shop'), hasLength(1));
      await replicaLedger.mergeSnapshot(await PayrollOwnerLedger(db,'shop').export(),canonical:true);
      expect((await LocalPayrollRepository(replica,business:'shop',owner:true).work(employee:'chris')).single['remaining_minutes'],1080);

    },
  );
}
