import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:drift/drift.dart';

import '../local/briskers_local_database.dart';
import 'lan_record_inventory.dart';

/// Compares job-scoped records without putting payroll data in the copy offer.
class LanCustomerTaskEvidence {
  const LanCustomerTaskEvidence(this.db);

  final BriskersLocalDatabase db;

  Future<Map<String, String>> read(String business) async {
    final tables = {
      for (final row
          in await db
              .customSelect("SELECT name FROM sqlite_master WHERE type='table'")
              .get())
        row.read<String>('name'),
    };
    final byJob = <String, List<String>>{};
    final jobsByTask = <Object?, String>{};
    final jobsByGeneralTask = <Object?, String>{};
    final jobsByCredit = <Object?, Set<String>>{};
    final jobsByPayment = <Object?, Set<String>>{};

    Future<List<Map<String, dynamic>>> rows(String table) async {
      if (!tables.contains(table)) return [];
      return (await db
              .customSelect(
                'SELECT * FROM $table WHERE business_id=?',
                variables: [Variable(business)],
              )
              .get())
          .map((row) => row.data)
          .toList();
    }

    void add(String table, String job, Map<String, dynamic> row) =>
        (byJob[job] ??= []).add(jsonEncode([table, row]));

    for (final table in const [
      'regular_payroll_tasks',
      'regular_payroll_shop_task_jobs',
      'local_job_assignments',
      'local_job_task_activity_v1',
      'regular_payroll_job_lead',
      'local_mechanic_work_credits_v1',
    ]) {
      for (final row in await rows(table)) {
        final job = row['job_id'] as String;
        add(table, job, row);
        if (table == 'regular_payroll_tasks') jobsByTask[row['id']] = job;
        if (table == 'regular_payroll_shop_task_jobs') {
          jobsByGeneralTask[row['task_id']] = job;
        }
        if (table == 'local_mechanic_work_credits_v1') {
          (jobsByCredit[row['allocation_id']] ??= {}).add(job);
          if (row['paid_operation_id'] case final String payment) {
            (jobsByPayment[payment] ??= {}).add(job);
          }
        }
      }
    }
    for (final table in const [
      'regular_payroll_portions',
      'regular_payroll_task_sources',
      'regular_payroll_estimates',
      'regular_payroll_assignment_meta',
      'regular_payroll_task_policy',
      'regular_task_schedule_v1',
      'regular_task_metadata',
    ]) {
      for (final row in await rows(table)) {
        final job = jobsByTask[row['task_id']];
        if (job == null) continue;
        add(table, job, row);
        if (table == 'regular_payroll_portions') {
          (jobsByCredit[row['id']] ??= {}).add(job);
        }
      }
    }
    for (final table in const [
      'regular_payroll_shop_tasks',
      'general_task_editor_v1',
    ]) {
      for (final row in await rows(table)) {
        final job =
            jobsByGeneralTask[row[table == 'regular_payroll_shop_tasks'
                ? 'id'
                : 'task_id']];
        if (job != null) add(table, job, row);
      }
    }
    for (final table in const [
      'regular_payroll_actual_time',
      'regular_payroll_carry_weeks_v1',
      'regular_payroll_owner_prior_paid_v1',
      'regular_payroll_paid_work',
      'regular_payroll_work_coverage',
    ]) {
      for (final row in await rows(table)) {
        for (final job
            in jobsByCredit[row['credit_id'] ?? row['allocation_id']] ??
                const <String>{}) {
          add(table, job, row);
          if (row['operation_id'] case final String payment) {
            (jobsByPayment[payment] ??= {}).add(job);
          }
        }
      }
    }
    for (final table in const [
      'regular_payroll_payments',
      'regular_payroll_paid_base',
      'regular_payroll_reversals_v1',
      'regular_payroll_amount_edits_v1',
    ]) {
      for (final row in await rows(table)) {
        for (final job
            in jobsByPayment[row['operation_id']] ?? const <String>{}) {
          add(table, job, row);
        }
      }
    }
    return {
      for (final entry in byJob.entries)
        LanRecordInventory.recordIdentity(
          business,
          'job',
          entry.key,
        ): base64UrlEncode(
          const DartSha256()
              .hashSync(utf8.encode(jsonEncode(entry.value..sort())))
              .bytes,
        ),
    };
  }
}
