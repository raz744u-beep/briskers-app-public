import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/services/lan_general_task_copy.dart';
import 'package:briskers_app/services/local_payroll_repository.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'copies a selected open general task once without payroll entries',
    () async {
      const business = 'shop';
      final source = BriskersLocalDatabase(NativeDatabase.memory());
      final receiver = BriskersLocalDatabase(NativeDatabase.memory());
      addTearDown(source.close);
      addTearDown(receiver.close);
      final sourceRepo = LocalPayrollRepository(
        source,
        business: business,
        owner: true,
      );
      final receiverRepo = LocalPayrollRepository(
        receiver,
        business: business,
        owner: true,
      );
      for (final repo in [sourceRepo, receiverRepo]) {
        await repo.prepare();
        await repo.db.customStatement(
          "INSERT INTO regular_payroll_employees (business_id,id,name,rate) "
          "VALUES ('shop','employee','Employee',0)",
        );
      }
      for (final db in [source, receiver]) {
        await db.customStatement(
          "INSERT INTO local_jobs (id,business_id,access_scope,title,status) "
          "VALUES ('job','shop','full','Service','open')",
        );
      }
      await sourceRepo.saveGeneralTask(
        operation: 'linked-task',
        employee: 'employee',
        description: 'Call customer',
        category: 'Office',
        job: 'job',
      );
      final id = await sourceRepo.saveGeneralTask(
        operation: 'supply-order',
        employee: 'employee',
        description: 'Order supplies',
        category: 'Office',
      );
      await sourceRepo.setTaskPriority('$id', 'High', general: true);
      await sourceRepo.saveGeneralTask(
        operation: 'unselected',
        employee: 'employee',
        description: 'Organize parts',
        category: 'Office',
      );
      await sourceRepo.saveGeneralTask(
        operation: 'reminder',
        employee: 'employee',
        description: 'Call supplier',
        category: 'Office',
        reminder: true,
        due: DateTime(2026, 12, 1),
      );
      final records = await LanGeneralTaskCopy(source).share(business);
      expect(records.map((row) => row['operation_id']), [
        'supply-order',
        'unselected',
      ]);
      final copy = LanGeneralTaskCopy(receiver);
      expect(await copy.copyMissing(business, records, {'supply-order'}), 1);
      expect(await copy.copyMissing(business, records, {'supply-order'}), 0);
      final task = await receiver
          .customSelect(
            'SELECT t.description,t.status,p.priority FROM regular_payroll_shop_tasks t '
            'JOIN task_priority_overrides_v1 p ON p.business_id=t.business_id '
            "AND p.task_kind='general' AND p.task_id=CAST(t.id AS TEXT)",
          )
          .getSingle();
      expect(task.data, {
        'description': 'Order supplies',
        'status': 'planned',
        'priority': 'High',
      });
      expect(
        await receiver
            .customSelect('SELECT * FROM regular_payroll_payments')
            .get(),
        isEmpty,
      );
      final linked = await LanGeneralTaskCopy(
        source,
      ).share(business, linked: true);
      expect(linked.single['operation_id'], 'linked-task');
      await receiver.customStatement(
        "UPDATE local_jobs SET title='Edited' WHERE id='job'",
      );
      expect(await copy.copyMissing(business, linked, {'linked-task'}), 0);
      await receiver.customStatement(
        "UPDATE local_jobs SET title='Service' WHERE id='job'",
      );
      expect(await copy.copyMissing(business, linked, {'linked-task'}), 1);
      expect(await copy.copyMissing(business, linked, {'linked-task'}), 0);
      expect(
        (await receiver
                .customSelect(
                  'SELECT job_id FROM regular_payroll_shop_task_jobs',
                )
                .getSingle())
            .read<String>('job_id'),
        'job',
      );
      expect(await receiver.select(receiver.syncOutbox).get(), isEmpty);
    },
  );
}
