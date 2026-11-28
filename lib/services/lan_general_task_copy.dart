import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:drift/drift.dart';

import '../local/briskers_local_database.dart';
import 'local_payroll_repository.dart';
import 'local_job_deletion_v3.dart';
import 'local_job_retirement.dart';
import 'local_job_quarantine.dart';

/// Copies independently identified general tasks without writing payroll.
class LanGeneralTaskCopy {
  LanGeneralTaskCopy(this.db);
  final BriskersLocalDatabase db;

  Future<List<Map<String, dynamic>>> share(
    String business, {
    bool linked = false,
  }) async {
    final table = await db
        .customSelect(
          "SELECT 1 FROM sqlite_master WHERE name='general_task_editor_v1' AND type='table'",
        )
        .getSingleOrNull();
    if (table == null) return [];
    final rows = await db
        .customSelect(
          '''
      SELECT m.operation_id, t.employee_id, t.description, t.category, t.due_at,
             COALESCE(p.priority,'Normal') AS priority, l.job_id
      FROM regular_payroll_shop_tasks t
      JOIN general_task_editor_v1 m ON m.business_id=t.business_id AND m.task_id=t.id
      LEFT JOIN task_priority_overrides_v1 p ON p.business_id=t.business_id
        AND p.task_kind='general' AND p.task_id=CAST(t.id AS TEXT)
      LEFT JOIN regular_payroll_shop_task_jobs l ON l.business_id=t.business_id AND l.task_id=t.id
      WHERE t.business_id=? AND t.status='planned' AND m.reminder_enabled=0
        AND l.job_id IS ${linked ? 'NOT ' : ''}NULL
      ORDER BY t.id
    ''',
          variables: [Variable(business)],
        )
        .get();
    final jobProofs = linked
        ? await _jobProofs(business)
        : const <String, String>{};
    return [
      for (final row in rows)
        if (!linked && valid(row.data))
          row.data
        else if (linked &&
            jobProofs.containsKey(row.data['job_id']) &&
            valid({...row.data, 'job_proof': jobProofs[row.data['job_id']]}))
          {...row.data, 'job_proof': jobProofs[row.data['job_id']]},
    ];
  }

  Future<Map<String, String>> _jobProofs(String business) async {
    final blocked = {
      ...await LocalJobRetirement.blockedJobIds(db, business),
      ...await LocalJobDeletionV3.blockedJobIds(db, business),
      ...await LocalJobQuarantine.blockedJobIds(db, business),
    };
    final jobs =
        await (db.select(db.localJobs)..where(
              (row) =>
                  row.businessId.equals(business) &
                  row.syncState.equals('synced') &
                  row.accessScope.equals('full'),
            ))
            .get();
    return {
      for (final job in jobs)
        if (!job.id.startsWith('local-') && !blocked.contains(job.id))
          job.id: base64UrlEncode(
            const DartSha256()
                .hashSync(utf8.encode(jsonEncode(job.toJson())))
                .bytes,
          ),
    };
  }

  static bool valid(Object? raw) =>
      raw is Map<String, dynamic> &&
      const ['operation_id', 'employee_id', 'description', 'category'].every(
        (field) =>
            raw[field] is String && (raw[field] as String).trim().isNotEmpty,
      ) &&
      (raw['due_at'] == null ||
          (raw['due_at'] is int &&
              (raw['due_at'] as int).abs() <= 8640000000000000)) &&
      ((raw['job_id'] == null && raw['job_proof'] == null) ||
          (raw['job_id'] is String && raw['job_proof'] is String)) &&
      const {'High', 'Normal', 'Low'}.contains(raw['priority']);

  Future<int> copyMissing(
    String business,
    List<Map<String, dynamic>> records,
    Set<String> approved,
  ) async {
    if (records.isEmpty || approved.isEmpty) return 0;
    final repository = LocalPayrollRepository(
      db,
      business: business,
      owner: true,
    );
    await repository.prepare();
    return db.transaction(() async {
      final jobProofs = records.any((row) => row['job_id'] != null)
          ? await _jobProofs(business)
          : const <String, String>{};
      final operations = <String>{};
      var copied = 0;
      for (final row in records) {
        if (!valid(row)) {
          throw const FormatException('Invalid general task copy.');
        }
        final operation = row['operation_id'] as String;
        if (!operations.add(operation)) {
          throw const FormatException('Duplicate general task identity.');
        }
        if (!approved.contains(operation)) continue;
        final job = row['job_id'] as String?;
        if (job != null && jobProofs[job] != row['job_proof']) continue;
        final employee = row['employee_id'] as String;
        final description = row['description'] as String;
        final category = row['category'] as String;
        final due = row['due_at'] as int?;
        final exists = await db
            .customSelect(
              '''
          SELECT 1 FROM regular_payroll_employees e
          WHERE e.business_id=? AND e.id=?
            AND NOT EXISTS (
              SELECT 1 FROM general_task_editor_v1 m
              WHERE m.business_id=e.business_id AND m.operation_id=?
            ) AND NOT EXISTS (
              SELECT 1 FROM regular_payroll_shop_tasks t
              LEFT JOIN regular_payroll_shop_task_jobs l ON l.business_id=t.business_id AND l.task_id=t.id
      WHERE t.business_id=e.business_id AND t.employee_id=e.id
                AND t.description=? AND t.category=? AND t.due_at IS ?
            )
        ''',
              variables: [
                Variable(business),
                Variable(employee),
                Variable(operation),
                Variable(description),
                Variable(category),
                Variable(due),
              ],
            )
            .getSingleOrNull();
        if (exists == null) continue;
        final id = await repository.saveGeneralTask(
          operation: operation,
          employee: employee,
          description: description,
          category: category,
          job: job,
          due: due == null ? null : DateTime.fromMillisecondsSinceEpoch(due),
        );
        await repository.setTaskPriority(
          '$id',
          row['priority'] as String,
          general: true,
        );
        copied++;
      }
      return copied;
    });
  }
}
