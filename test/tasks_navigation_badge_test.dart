import 'dart:async';

import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/services/local_payroll_repository.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'Tasks badge follows committed progress and counts a split task once',
    () async {
      final db = BriskersLocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repository = LocalPayrollRepository(
        db,
        business: 'shop',
        owner: true,
      );
      final counts = StreamIterator(repository.watchInProgressTaskCount());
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
          "('shop','a','task','a','In Progress',0,NULL),"
          "('shop','b','task','b','In Progress',0,NULL)",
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
      expect(counts.current, 1);

      await expectLater(
        db.transaction<void>(() async {
          await db.customStatement(
            "UPDATE regular_payroll_portions SET state='Done'",
          );
          throw StateError('Rollback');
        }),
        throwsStateError,
      );
      await db.customStatement(
        "UPDATE regular_payroll_shop_tasks SET status='in_progress' WHERE business_id='shop'",
      );
      expect(await counts.moveNext(), isTrue);
      expect(counts.current, 2);

      await db.transaction(() async {
        await db.customStatement(
          "UPDATE regular_payroll_portions SET state='Done'",
        );
        await db.customStatement(
          "UPDATE regular_payroll_shop_tasks SET status='done' WHERE business_id='shop'",
        );
      });
      expect(await counts.moveNext(), isTrue);
      expect(counts.current, 0);
    },
  );
}
