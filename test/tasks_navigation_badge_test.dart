import 'dart:async';

import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/services/local_payroll_repository.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('dashboard separates task statuses and counts overdue work', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LocalPayrollRepository(db, business: 'shop', owner: true);
    await repo.prepare();
    await db.customStatement(
      "INSERT INTO regular_payroll_tasks VALUES ('shop','service','job','line','Repair',60)",
    );
    await db.customStatement(
      "INSERT INTO regular_task_schedule_v1 (business_id,task_id,start_date,end_date) "
      "VALUES ('shop','service','2000-01-01','2000-01-02')",
    );
    await db.customStatement(
      "INSERT INTO regular_payroll_shop_tasks (business_id,employee_id,description,category,due_at,status) "
      "VALUES ('shop','a','Call','Shop',0,'in_progress'),"
      "('shop','a','Order','Shop',NULL,'planned'),"
      "('shop','a','Complete','Shop',0,'done'),"
      "('other','a','Other','Shop',0,'planned')",
    );
    expect(await repo.watchDashboardTaskCounts().first, (
      serviceOpen: 1, serviceInProgress: 0, generalOpen: 1,
      generalInProgress: 1, overdue: 2,
    ));
  });

  test('Tasks badge counts active work once per task', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = LocalPayrollRepository(
      db,
      business: 'shop',
      owner: true,
    );
    final counts = StreamIterator(repository.watchActiveTaskCount());
    addTearDown(counts.cancel);
    expect(await counts.moveNext(), isTrue);
    expect(counts.current, 0);

    await repository.prepare();
    await db.transaction(() async {
      await db.customStatement(
        "INSERT INTO regular_payroll_employees VALUES "
        "('shop','a','Mechanic A',4000,0),('shop','b','Mechanic B',3500,0)",
      );
      await db.customStatement(
        "INSERT INTO regular_payroll_tasks VALUES ('shop','task','job','line','Repair',120)",
      );
      await db.customStatement(
        "INSERT INTO regular_payroll_portions VALUES "
        "('shop','a','task','a','Open',0,NULL),"
        "('shop','b','task','b','Open',0,NULL)",
      );
      await db.customStatement(
        "INSERT INTO local_mechanic_work_credits_v1 "
        "(business_id,allocation_id,job_id,labor_line_id,task_id,employee_id,actual_minutes,rate_cents) "
        "VALUES ('shop','a','job','line','task','a',0,4000),"
        "('shop','b','job','line','task','b',0,3500)",
      );
      await db.customStatement(
        "INSERT INTO regular_payroll_shop_tasks (business_id,employee_id,description,category,status) "
        "VALUES ('shop','a','Parts','Shop','planned'),"
        "('other','a','Other shop','Shop','in_progress')",
      );
    });
    expect(await counts.moveNext(), isTrue);
    expect(counts.current, 2);

    await expectLater(
      db.transaction<void>(() async {
        await db.customStatement(
          "UPDATE regular_payroll_portions SET state='Done'",
        );
        throw StateError('Rollback');
      }),
      throwsStateError,
    );
    await db.transaction(() async {
      await db.customStatement(
        "UPDATE regular_payroll_portions SET state='In Progress' WHERE id='a'",
      );
      await db.customStatement(
        "INSERT INTO regular_payroll_tasks VALUES "
        "('shop','unassigned','job','unassigned','Unassigned service',60),"
        "('shop','historical','job','historical','Historical labor',60)",
      );
      await db.customStatement(
        "INSERT INTO local_documents(id,business_id,kind,job_id,total,document_date,status) "
        "VALUES ('old','shop','invoice','job',100,'2026-11-01','issued')",
      );
      await db.customStatement(
        "INSERT INTO regular_payroll_task_sources(business_id,task_id,invoice_id,line_id,source_kind) "
        "VALUES ('shop','historical','old','historical','invoice')",
      );
    });
    expect(await counts.moveNext(), isTrue);
    expect(counts.current, 3);

    await db.transaction(() async {
      await db.customStatement(
        "UPDATE regular_payroll_portions SET state='Done'",
      );
      await db.customStatement(
        "UPDATE regular_payroll_shop_tasks SET status='done' WHERE business_id='shop'",
      );
      await db.customStatement(
        "DELETE FROM regular_payroll_tasks WHERE id='unassigned'",
      );
    });
    expect(await counts.moveNext(), isTrue);
    expect(counts.current, 0);
  });
}
