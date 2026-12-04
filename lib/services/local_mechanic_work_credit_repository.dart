import 'package:drift/drift.dart';
import '../local/briskers_local_database.dart';
import '../local/local_database_provider.dart';

/// Durable business-scoped mechanic work portions.
class LocalMechanicWorkCreditRepository {
  LocalMechanicWorkCreditRepository({BriskersLocalDatabase? database})
      : _db = database ?? localDatabase;
  final BriskersLocalDatabase _db;

  static Future<void> prepareEstimates(BriskersLocalDatabase db) =>
      db.customStatement('''
        CREATE TABLE IF NOT EXISTS regular_payroll_estimates (
          business_id TEXT NOT NULL, task_id TEXT NOT NULL,
          employee_id TEXT NOT NULL, minutes INTEGER NOT NULL CHECK(minutes>=0),
          PRIMARY KEY(business_id,task_id,employee_id)
        )
      ''');

  Future<void> prepare() async {
    await prepareEstimates(_db);
    await _db.customStatement('''
    CREATE TABLE IF NOT EXISTS local_mechanic_work_credits_v1 (
      business_id TEXT NOT NULL,
      allocation_id TEXT NOT NULL,
      job_id TEXT NOT NULL,
      labor_line_id TEXT NOT NULL,
      task_id TEXT NOT NULL,
      employee_id TEXT NOT NULL,
      actual_minutes INTEGER NOT NULL CHECK (actual_minutes >= 0),
      rate_cents INTEGER NOT NULL CHECK (rate_cents >= 0),
      completed INTEGER NOT NULL DEFAULT 0 CHECK (completed IN (0, 1)),
      paid_operation_id TEXT,
      revision INTEGER NOT NULL DEFAULT 1 CHECK (revision >= 1),
      PRIMARY KEY (business_id, allocation_id),
      UNIQUE (business_id, task_id, employee_id, allocation_id)
    )
  ''');
    await _db.customStatement('''
      CREATE TABLE IF NOT EXISTS regular_payroll_work_coverage (
        business_id TEXT NOT NULL, credit_id TEXT NOT NULL,
        operation_id TEXT NOT NULL, minutes INTEGER NOT NULL CHECK(minutes>0),
        amount INTEGER NOT NULL CHECK(amount>=0), snapshot TEXT NOT NULL,
        PRIMARY KEY(business_id,credit_id,operation_id)
      )
    ''');
    // Receipt coverage stays frozen. An explicitly paid In Progress portion
    // can finish at the current saved plan, including Owner corrections made
    // after a receipt was recorded.
    await _db.transaction(() async {
      await _db.customStatement('''
      CREATE TRIGGER IF NOT EXISTS payroll_covered_work_immutable_v3
      BEFORE UPDATE OF actual_minutes, rate_cents, completed, employee_id, job_id,
        labor_line_id, task_id, allocation_id, business_id
      ON local_mechanic_work_credits_v1
      WHEN EXISTS (SELECT 1 FROM regular_payroll_work_coverage
        WHERE business_id=OLD.business_id AND credit_id=OLD.allocation_id)
      AND NOT (
        OLD.completed=0 AND NEW.completed=1 AND NEW.revision>OLD.revision
        AND NEW.business_id=OLD.business_id AND NEW.allocation_id=OLD.allocation_id
        AND NEW.task_id=OLD.task_id AND NEW.employee_id=OLD.employee_id
        AND NEW.job_id=OLD.job_id AND NEW.labor_line_id=OLD.labor_line_id
        AND NEW.rate_cents=OLD.rate_cents AND NEW.paid_operation_id IS OLD.paid_operation_id
        AND NEW.actual_minutes>0
        AND EXISTS(SELECT 1 FROM regular_payroll_estimates e
          WHERE e.business_id=OLD.business_id AND e.task_id=OLD.task_id
            AND e.employee_id=OLD.employee_id AND e.minutes=NEW.actual_minutes)
        AND NOT EXISTS(SELECT 1 FROM regular_payroll_work_coverage w
          WHERE w.business_id=OLD.business_id AND w.credit_id=OLD.allocation_id
          AND COALESCE(json_extract(w.snapshot,'\$.in_progress_payment'),0)!=1)
        AND NEW.actual_minutes>=(SELECT SUM(w.minutes) FROM regular_payroll_work_coverage w
          WHERE w.business_id=OLD.business_id AND w.credit_id=OLD.allocation_id)
      )
      BEGIN SELECT RAISE(ABORT,'Paid work is immutable'); END
      ''');
      await _db.customStatement('DROP TRIGGER IF EXISTS payroll_covered_work_immutable');
      await _db.customStatement('DROP TRIGGER IF EXISTS payroll_covered_work_immutable_v2');
    });
    await _db.customStatement('''
      CREATE TRIGGER IF NOT EXISTS payroll_covered_work_no_delete
      BEFORE DELETE ON local_mechanic_work_credits_v1
      WHEN EXISTS (SELECT 1 FROM regular_payroll_work_coverage
        WHERE business_id=OLD.business_id AND credit_id=OLD.allocation_id)
      BEGIN SELECT RAISE(ABORT,'Paid work is immutable'); END
    ''');
    for (final action in ['UPDATE', 'DELETE']) {
      await _db.customStatement(
        'CREATE TRIGGER IF NOT EXISTS payroll_coverage_no_$action BEFORE $action '
        "ON regular_payroll_work_coverage BEGIN SELECT RAISE(ABORT,'Paid work is immutable'); END",
      );
    }
  }

  /// The caller supplies a stable allocation identity originating in the
  /// actual labor task / mechanic assignment. This does not infer worked time.
  /// Replaying an identical creation is harmless; changed identity fails.
  Future<bool> createAssignment({
    required String businessId,
    required String allocationId,
    required String jobId,
    required String laborLineId,
    required String taskId,
    required String employeeId,
    required int actualMinutes,
    required int rateCents,
  }) async {
    final ids = [businessId, allocationId, jobId, laborLineId, taskId, employeeId];
    if (ids.any((id) => id.trim().isEmpty) ||
        actualMinutes < 0 || rateCents < 0) {
      throw ArgumentError('Invalid work allocation');
    }
    await prepare();
    return _db.transaction(() async {
      final rows = await _db.customSelect('''
        SELECT job_id, labor_line_id, task_id, employee_id,
               actual_minutes, rate_cents
        FROM local_mechanic_work_credits_v1
        WHERE business_id = ? AND allocation_id = ?
      ''', variables: [Variable<String>(businessId),
        Variable<String>(allocationId)]).get();
      if (rows.isNotEmpty) {
        final row = rows.single;
        if (row.read<String>('job_id') != jobId ||
            row.read<String>('labor_line_id') != laborLineId ||
            row.read<String>('task_id') != taskId ||
            row.read<String>('employee_id') != employeeId ||
            row.read<int>('actual_minutes') != actualMinutes ||
            row.read<int>('rate_cents') != rateCents) {
          throw StateError('Conflicting work allocation replay');
        }
        return false;
      }
      await _db.customStatement('''
        INSERT INTO local_mechanic_work_credits_v1
        (business_id, allocation_id, job_id, labor_line_id, task_id,
         employee_id, actual_minutes, rate_cents)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ''', [businessId, allocationId, jobId, laborLineId, taskId,
        employeeId, actualMinutes, rateCents]);
      return true;
    });
  }

  /// One mechanic can finish without completing another mechanic's portion.
  /// A paid allocation is immutable even when a job is reopened.
  Future<bool> markDone({
    required String businessId,
    required String allocationId,
    required String employeeId,
  }) async {
    if ([businessId, allocationId, employeeId]
        .any((id) => id.trim().isEmpty)) {
      throw ArgumentError('Missing work allocation identity');
    }
    await prepare();
    return _db.transaction(() async {
      final rows = await _db.customSelect('''
        SELECT completed, paid_operation_id
        FROM local_mechanic_work_credits_v1
        WHERE business_id = ? AND allocation_id = ? AND employee_id = ?
      ''', variables: [Variable<String>(businessId),
        Variable<String>(allocationId), Variable<String>(employeeId)]).get();
      if (rows.isEmpty || rows.single.read<int>('completed') == 1 ||
          rows.single.read<String?>('paid_operation_id') != null) {
        return false;
      }
      await _db.customStatement('''
        UPDATE local_mechanic_work_credits_v1
        SET completed = 1, revision = revision + 1
        WHERE business_id = ? AND allocation_id = ? AND employee_id = ?
          AND completed = 0 AND paid_operation_id IS NULL
      ''', [businessId, allocationId, employeeId]);
      return true;
    });
  }

  /// Version-checked local editing for a mechanic work portion.
  /// A paid portion is frozen. Completion of one employee never completes
  /// another employee's portion on a shared task.
  Future<void> recordWork({
    required String businessId,
    required String allocationId,
    required String employeeId,
    required int expectedRevision,
    required int actualMinutes,
    required bool completed,
  }) async {
    if ([businessId, allocationId, employeeId].any((id) => id.trim().isEmpty) || actualMinutes < 0) {
      throw ArgumentError('Invalid work identity or minutes');
    }
    await prepare();
    await _db.transaction(() async {
      final rows = await _db.customSelect(
        'SELECT revision, paid_operation_id FROM local_mechanic_work_credits_v1 WHERE business_id=? AND allocation_id=? AND employee_id=?',
        variables: [Variable<String>(businessId), Variable<String>(allocationId), Variable<String>(employeeId)],
      ).get();
      if (rows.length != 1 || rows.single.read<int>('revision') != expectedRevision || rows.single.read<String?>('paid_operation_id') != null) {
        throw StateError('Work changed or is already paid');
      }
      await _db.customStatement(
        'UPDATE local_mechanic_work_credits_v1 SET actual_minutes=?, completed=?, revision=revision+1 WHERE business_id=? AND allocation_id=? AND employee_id=?',
        [actualMinutes, completed ? 1 : 0, businessId, allocationId, employeeId],
      );
    });
  }

  Future<List<Map<String, Object?>>> completedUnpaid({
    required String businessId,
    required String employeeId,
  }) async {
    if (businessId.trim().isEmpty || employeeId.trim().isEmpty) {
      throw ArgumentError('Business and employee required');
    }
    await prepare();
    final rows = await _db.customSelect('''
      SELECT allocation_id, job_id, labor_line_id, task_id,
             employee_id, actual_minutes, rate_cents, revision
      FROM local_mechanic_work_credits_v1
      WHERE business_id = ? AND employee_id = ? AND completed = 1
        AND paid_operation_id IS NULL ORDER BY allocation_id
    ''', variables: [Variable<String>(businessId),
      Variable<String>(employeeId)]).get();
    return rows.map((row) => Map<String, Object?>.unmodifiable({
      for (final name in ['allocation_id', 'job_id', 'labor_line_id',
        'task_id', 'employee_id'])
        name: row.read<String>(name),
      for (final name in ['actual_minutes', 'rate_cents', 'revision'])
        name: row.read<int>(name),
    })).toList(growable: false);
  }
}
