import 'dart:convert';
import 'package:drift/drift.dart';
import '../local/briskers_local_database.dart';
import 'local_payroll_repository.dart';
import 'local_document_sql_store.dart';
import 'local_job_work_date.dart';
import 'local_job_work_state.dart';
import 'local_job_deletion_v3.dart';
import 'local_job_quarantine.dart';
import 'local_job_retirement.dart';
import 'local_document_detail_cache.dart';
import 'payroll_owner_lease.dart';

/// Transfers only the existing payroll ledger. Real financial documents are
/// neither replaced nor uploaded. Local pending shop operations are untouched.
class PayrollOwnerLedger {
  PayrollOwnerLedger(this.db, this.business, {LocalPayrollRepository? repository})
      : _repository=repository;
  final LocalPayrollRepository? _repository;
  final BriskersLocalDatabase db;
  final String business;
  static const tables = [
    'regular_payroll_jobs', 'regular_payroll_employees', 'regular_payroll_tasks',
    'regular_payroll_task_sources', 'regular_task_schedule_v1', 'regular_task_metadata', 'local_job_work_dates', 'regular_payroll_estimates',
    'regular_payroll_portions', 'local_mechanic_work_credits_v1', 'regular_payroll_progress_claims', 'regular_payroll_assignment_outgoing',
    'regular_payroll_advances', 'regular_payroll_payments',
    'regular_payroll_paid_work', 'regular_payroll_paid_base',
    'regular_payroll_work_coverage', 'regular_payroll_reversals_v1', 'regular_payroll_amount_edits_v1', 'regular_payroll_weekly_defaults',
    'regular_payroll_audit', 'regular_payroll_sync_outbox',
    'regular_payroll_owner_prior_paid_v1',
    'regular_payroll_assignment_meta', 'regular_payroll_task_policy', 'regular_payroll_actual_time', 'regular_payroll_job_lead',
  ];
  // Older devices can still read the v2 ledger and skip these additional rows.
  static const _historyTables = [
    'local_job_task_activity_v1',
    'regular_payroll_task_order',
    'task_priority_overrides_v1',
    'regular_payroll_carry_weeks_v1',
  ];
  static const _revisionFields = {
    'regular_payroll_portions': 'version',
    'local_mechanic_work_credits_v1': 'revision',
    'regular_payroll_assignment_outgoing': 'revision',
    'regular_payroll_assignment_meta': 'revision',
    'regular_payroll_actual_time': 'revision',
    'regular_payroll_job_lead': 'revision',
    'local_job_task_activity_v1': 'revision',
    'regular_task_schedule_v1': 'revision',
    'regular_task_metadata': 'revision',
  };
  static const immutable = {
    'regular_payroll_owner_prior_paid_v1',
    'regular_payroll_payments', 'regular_payroll_paid_work',
    'regular_payroll_paid_base', 'regular_payroll_work_coverage', 'regular_payroll_reversals_v1', 'regular_payroll_amount_edits_v1',
  };
  Future<void> prepare() async {
    await (_repository ?? LocalPayrollRepository(db, business: business, owner: true)).prepare();
    await LocalDocumentSqlStore.ensure(db);
    await LocalJobWorkDate(db).prepare();
    await LocalJobWorkState(db).prepare();
    await db.customStatement('CREATE TABLE IF NOT EXISTS regular_payroll_assignment_outgoing '
      '(business_id TEXT NOT NULL,peer TEXT NOT NULL,credit TEXT NOT NULL,revision INTEGER NOT NULL,body TEXT NOT NULL,'
      'PRIMARY KEY(business_id,peer,credit))');
    await db.customStatement('CREATE TABLE IF NOT EXISTS payroll_owner_pending_v2 '
      '(business_id TEXT NOT NULL,operation TEXT NOT NULL,request TEXT NOT NULL,'
      "state TEXT NOT NULL DEFAULT 'pending',reason TEXT NOT NULL,"
      'PRIMARY KEY(business_id,operation))');
  }
  Variable _variable(Object? value) => value is int ? Variable<int>(value)
      : value is double ? Variable<double>(value) : value is bool ? Variable<bool>(value)
      : Variable<String>(value as String?);
  Future<List<Map<String, dynamic>>> _rows(String table) async =>
      (await db.customSelect('SELECT * FROM $table WHERE business_id=?'
        "${table == 'task_priority_overrides_v1' ? " AND task_kind='labor'" : ''}",
        variables: [Variable(business)]).get()).map((r) => r.data).toList();

  Future<String> export() async {
    await prepare();
    return db.transaction(() async {
      final snapshot = {for (final table in tables) table: await _rows(table)};
      const edits = 'regular_payroll_amount_edits_v1';
      if (snapshot[edits]!.isEmpty) snapshot.remove(edits);
      return jsonEncode({
        'business': business, 'version': 2,
        'references': await _references(), 'tables': snapshot,
        'taskHistory': {for (final table in _historyTables) table: await _rows(table)},
      });
    });
  }

  Future<Map<String, dynamic>> _references() async {
    final jobs = await db.customSelect(
      'SELECT j.* FROM local_jobs j WHERE j.business_id=? AND EXISTS '
      '(SELECT 1 FROM regular_payroll_tasks t WHERE t.business_id=j.business_id AND t.job_id=j.id)',
      variables: [Variable(business)]).get();
    final documents = await db.customSelect(
      'SELECT d.* FROM local_documents d WHERE d.business_id=? AND EXISTS '
      '(SELECT 1 FROM regular_payroll_task_sources s WHERE s.business_id=d.business_id AND s.invoice_id=d.id)',
      variables: [Variable(business)]).get();
    final details = <Map<String, dynamic>>[];
    for (final document in documents) {
      final key = LocalDocumentDetailCache.key(business, document.read<String>('id'));
      final detail = await LocalDocumentSqlStore.read(db, key);
      if (detail != null) {
        details.add({'cache_key': key, 'payload_json': detail});
      }
    }
    final assignments = await db.customSelect('SELECT a.* FROM local_job_assignments a WHERE a.business_id=? AND EXISTS '
      '(SELECT 1 FROM regular_payroll_tasks t WHERE t.business_id=a.business_id AND t.job_id=a.job_id)',
      variables: [Variable(business)]).get();
    return {'local_jobs': jobs.map((r) => r.data).toList(),
      'local_job_assignments': assignments.map((r) => r.data).toList(),
      'local_documents': documents.map((r) => r.data).toList(), 'details': details};
  }

  /// A non-holder can contribute newer task progress, never financial history.
  /// Canonical import is allowed only for a verified, fenced lease offer.
  Future<void> mergeSnapshot(String body, {required bool canonical}) async {
    final bundle = Map<String, dynamic>.from(jsonDecode(body) as Map);
    if (bundle['business'] != business || bundle['version'] != 2) {
      throw StateError('Payroll snapshot belongs to a different shop.');
    }
    final incoming = Map<String, dynamic>.from(bundle['tables'] as Map);
    incoming.putIfAbsent('regular_payroll_amount_edits_v1', () => []);
    if (incoming.keys.any((key) => !tables.contains(key)) ||
        tables.any((table) => incoming[table] is! List)) {
      throw const PayrollPending('Both Owner devices must use the current Briskers payroll version before sharing this ledger. Existing records were preserved.');
    }
    final history = bundle['taskHistory'] as Map? ?? const {};
    if (history.keys.any((key) => !_historyTables.contains(key)) ||
        history.values.any((value) => value is! List)) {
      throw StateError('Invalid service-task history.');
    }
    await prepare();
    await db.transaction(() async {
      final blockedJobs = {
        ...await LocalJobDeletionV3.blockedJobIds(db, business),
        ...await LocalJobRetirement.blockedJobIds(db, business),
        ...await LocalJobQuarantine.blockedJobIds(db, business),
      };
      final blockedDocuments = await LocalJobDeletionV3.blockedDocumentIds(db, business);
      final references = bundle['references'];
      if (references is Map) {
        for (final table in ['local_jobs', 'local_documents', 'local_job_assignments']) {
          final info = await db.customSelect('PRAGMA table_info($table)').get();
          final columns = info.map((r) => r.read<String>('name')).toSet();
          for (final raw in references[table] as List? ?? []) {
            final row = Map<String, dynamic>.from(raw as Map);
            if (row['business_id'] != business || row.keys.any((key) => !columns.contains(key))) {
              throw StateError('Invalid payroll source reference.');
            }
            final job = table == 'local_jobs' ? row['id'] : row['job_id'];
            if (blockedJobs.contains(job) ||
                table == 'local_documents' && blockedDocuments.contains(row['id'])) {
              continue;
            }
            // Readable reference copies never replace pending local shop edits.
            await db.customStatement('INSERT OR IGNORE INTO $table(${row.keys.join(',')}) '
              'VALUES(${row.keys.map((_) => '?').join(',')})', row.values.toList());
          }
        }
        for (final raw in references['details'] as List? ?? []) {
          final row = Map<String, dynamic>.from(raw as Map);
          final key = row['cache_key'] as String;
          final detail = jsonDecode(row['payload_json'] as String) as Map;
          if (key != LocalDocumentDetailCache.key(business, detail['id'] as String) ||
              (detail['business_id'] != null && detail['business_id'] != business)) {
            throw StateError('Invalid payroll document reference.');
          }
          if (!blockedDocuments.contains(detail['id']) &&
              !blockedJobs.contains(detail['job_id']) &&
              !await LocalDocumentSqlStore.deleted(db, key)) {
            await db.customStatement('INSERT OR IGNORE INTO local_document_details VALUES(?,?)',
              [key, row['payload_json']]);
          }
        }
      }
      // Refuse to overwrite divergent payments or omit locally recorded history.
      for (final table in immutable) {
        final rows = (incoming[table] as List).cast<Map>();
        final localRows = await _rows(table);
        if (!canonical && rows.any((row) => !localRows.any((local) => _same(row, local)))) {
          throw const PayrollPending('Payment pending: Owner payment histories differ. No records were overwritten.');
        }
        for (final local in localRows) {
          if (canonical && !rows.any((r) => _same(r, local))) {
            throw const PayrollPending('Payment pending: payroll histories differ and require reconciliation. Existing records were preserved.');
          }
        }
      }
      if (canonical) {
        final audit = (incoming['regular_payroll_audit'] as List).cast<Map>();
        for (final local in await _rows('regular_payroll_audit')) {
          if (!audit.any((row) => row['operation_id'] == local['operation_id'] &&
              row['event'] == local['event'] && row['payload'] == local['payload'])) {
            throw const PayrollPending('Payment pending: an existing advance or repayment is not reconciled. Records were preserved.');
          }
        }
      }
      if (!canonical) {
        for (final raw in incoming['regular_payroll_sync_outbox'] as List) {
          final row = raw as Map;
          if (row['business_id'] != business) {
            throw StateError('Invalid payroll acknowledgment scope.');
          }
          if (row['state'] == 'reconciled') {
            await db.customStatement("UPDATE regular_payroll_sync_outbox SET state='reconciled' "
              'WHERE business_id=? AND operation_id=? AND payload=?',
              [business, row['operation_id'], row['payload']]);
          }
        }
      }
      final activityJobs = <String>{};
      for (final table in [...tables, ...history.keys.cast<String>()]) {
        if (!canonical && (immutable.contains(table) ||
            ['regular_payroll_advances', 'regular_payroll_audit',
             'regular_payroll_weekly_defaults', 'regular_payroll_sync_outbox', 'regular_payroll_assignment_outgoing',
             'regular_payroll_carry_weeks_v1'].contains(table))) { continue; }
        final info = await db.customSelect('PRAGMA table_info($table)').get();
        final columns = info.map((r) => r.read<String>('name')).toList();
        final primary = info.where((r) => r.read<int>('pk') > 0)
          .map((r) => r.read<String>('name')).toList();
        for (final raw in (incoming[table] ?? history[table]) as List) {
          final row = Map<String, dynamic>.from(raw as Map);
          if (row['business_id'] != business || row.keys.any((key) => !columns.contains(key))) {
            throw StateError('Invalid payroll snapshot row.');
          }
          if (table == 'task_priority_overrides_v1' && row['task_kind'] != 'labor') {
            throw StateError('Invalid service-task priority.');
          }
          if (table == 'local_job_task_activity_v1') {
            if (blockedJobs.contains(row['job_id'])) continue;
            final credit = await db.customSelect(
              'SELECT c.revision,c.job_id,p.state FROM local_mechanic_work_credits_v1 c '
              'JOIN regular_payroll_portions p ON p.business_id=c.business_id AND p.id=c.allocation_id '
              'WHERE c.business_id=? AND c.allocation_id=?',
              variables: [Variable(business), Variable(row['allocation_id'] as String)],
            ).getSingleOrNull();
            if (credit == null || credit.data['job_id'] != row['job_id'] ||
                credit.data['revision'] != row['revision'] || credit.data['state'] != row['state']) {
              continue;
            }
            if (row['started'] == 1) activityJobs.add(row['job_id'] as String);
          }
          if (table == 'regular_payroll_audit') {
            row.remove('id');
            final existing = await db.customSelect(
              'SELECT id FROM $table WHERE business_id=? AND operation_id=? AND event=? AND payload=?',
              variables: [business, row['operation_id'], row['event'], row['payload']]
                .map(_variable).toList(),
            ).get();
            if (existing.isNotEmpty) continue;
            await _insert(table, row);
            continue;
          }
          final where = primary.map((key) => '$key=?').join(' AND ');
          final existing = await db.customSelect('SELECT * FROM $table WHERE $where',
            variables: primary.map((key) => _variable(row[key])).toList()).get();
          if(table=='regular_payroll_task_policy' && existing.isNotEmpty && existing.single.data['manual_override']==1 && row['manual_override']==0) {
            continue;
          }
          if (existing.isEmpty) {
            await _insert(table, row);
          } else if (!_same(existing.single.data, row)) {
            if (immutable.contains(table) || table == 'regular_payroll_progress_claims') {
              throw StateError('Conflicting immutable payroll record.');
            }
            final prior = existing.single.data;
            if(table=='regular_payroll_actual_time'){
              final paid=await db.customSelect(
                    'SELECT credit_id,snapshot,minutes FROM regular_payroll_work_coverage WHERE business_id=? AND credit_id=?',
                variables:[Variable(business),Variable(row['credit_id'] as String)]).get();
              final completed = await db
                  .customSelect(
                    'SELECT c.actual_minutes,p.state,e.minutes AS assigned FROM local_mechanic_work_credits_v1 c JOIN regular_payroll_portions p ON p.business_id=c.business_id AND p.id=c.allocation_id JOIN regular_payroll_estimates e ON e.business_id=c.business_id AND e.task_id=c.task_id AND e.employee_id=c.employee_id WHERE c.business_id=? AND c.allocation_id=?',
                    variables: [
                      Variable(business),
                      Variable(row['credit_id'] as String),
                    ],
                  )
                  .get();
              final explicitFinish =
                  canonical &&
                  completed.length == 1 &&
                  completed.single.data['state'] == 'Done' &&
                  completed.single.data['actual_minutes'] == row['minutes'] &&
                  completed.single.data['assigned'] == row['minutes'] &&
                  (row['revision'] as int) > (prior['revision'] as int) &&
                  paid.every(
                    (p) =>
                        (jsonDecode(p.read<String>('snapshot'))
                            as Map)['in_progress_payment'] ==
                        true,
                  ) &&
                  paid.fold<int>(0, (n, p) => n + p.read<int>('minutes')) <=
                      (row['minutes'] as int);
              if(paid.isNotEmpty && row['minutes']!=prior['minutes'] &&
                  !explicitFinish) {
                throw const PayrollPending('Recorded actual work differs from paid history. Existing records were preserved.');
              }
            }

            final field = _revisionFields[table];
            if (field != null) {
              final previous = prior[field] as int;
              final next = row[field] as int;
              if (next < previous) continue;
              if (next == previous) {
                // The final payment marker is set without rewriting work revision.
                if (canonical && table == 'local_mechanic_work_credits_v1' &&
                    row['paid_operation_id'] != null && prior['paid_operation_id'] == null &&
                    _same({...row, 'paid_operation_id': null}, prior)) {
                  await db.customStatement('UPDATE $table SET paid_operation_id=? WHERE $where',
                    [row['paid_operation_id'], ...primary.map((key) => row[key])]);
                  continue;
                }
                if (!canonical && table == 'local_mechanic_work_credits_v1' &&
                    prior['paid_operation_id'] != null && row['paid_operation_id'] == null &&
                    _same({...prior, 'paid_operation_id': null}, row)) { continue; }
                throw const PayrollPending('Payment pending: mechanic work differs. Reconcile the task before payment.');
              }
            } else if (!canonical) {
              // Unversioned edits must be reconciled explicitly, not silently won.
              continue;
            }
            final changed = row.keys.where((key) => !primary.contains(key) && row[key] != prior[key]).toList();
            await db.customStatement('UPDATE $table SET ${changed.map((key) => '$key=?').join(',')} WHERE $where',
              [...changed.map((key) => row[key]), ...primary.map((key) => row[key])]);
          }
        }
      }
      for (final job in activityJobs) {
        await db.customUpdate(
          '''UPDATE local_jobs
          SET status='in_progress',status_name='In Progress',status_color='#1674DB',status_icon='sync'
          WHERE business_id=? AND id=? AND lower(status) IN ('open','not_started') AND completed_at IS NULL
          AND NOT EXISTS (SELECT 1 FROM local_job_status_intent_v1 i
            WHERE i.business_id=local_jobs.business_id AND i.job_id=local_jobs.id AND i.origin='owner')
          AND NOT EXISTS (SELECT 1 FROM sync_outbox o
            WHERE o.business_id=local_jobs.business_id AND o.entity_id=local_jobs.id AND o.state='pending')''',
          variables: [Variable(business), Variable(job)],
          updates: {db.localJobs},
        );
      }
      if (activityJobs.isNotEmpty) {
        db.notifyUpdates({const TableUpdate('local_jobs')});
      }
      // Only task-assignment projections change here, never invoices or money.
      for(final lead in await _rows('regular_payroll_job_lead')){
        if (blockedJobs.contains(lead['job_id'])) continue;
        final pending=await db.customSelect("SELECT id,payload_json FROM sync_outbox WHERE business_id=? AND entity_type='job_admin' AND entity_id=? AND state='pending'",
          variables:[Variable(business),Variable(lead['job_id'] as String)]).get();
        for(final op in pending){
          final p=jsonDecode(op.read<String>('payload_json')) as Map;
          if(p['assignment_changed']==true && p['employee_id']!=lead['employee_id']){
            await db.customStatement("UPDATE sync_outbox SET state='conflict' WHERE id=? AND business_id=?",[op.read<int>('id'),business]);
          }
        }
        await db.customStatement('UPDATE local_jobs SET assigned_employee_id=?,assigned_employee_name=?,is_unassigned=? WHERE business_id=? AND id=?',
          [lead['employee_id'],lead['employee_name'],lead['employee_id']==null?1:0,business,lead['job_id']]);
      }
      final invalid = await db.customSelect(
        'SELECT 1 FROM regular_payroll_payments WHERE business_id=? '
        'AND (gross<0 OR repayment<0 OR net<0 OR net<>gross-repayment) '
        'UNION ALL SELECT 1 FROM regular_payroll_work_coverage w '
        'LEFT JOIN local_mechanic_work_credits_v1 c ON c.business_id=w.business_id AND c.allocation_id=w.credit_id '
        'LEFT JOIN regular_payroll_payments p ON p.business_id=w.business_id AND p.operation_id=w.operation_id '
        'WHERE w.business_id=? AND (c.allocation_id IS NULL OR p.operation_id IS NULL OR c.employee_id<>p.employee_id) '
        'UNION ALL SELECT 1 FROM local_mechanic_work_credits_v1 c WHERE c.business_id=? '
        'AND COALESCE((SELECT SUM(minutes) FROM regular_payroll_active_coverage_v1 w '
            'WHERE w.business_id=c.business_id AND w.credit_id=c.allocation_id),0)>CASE WHEN EXISTS(SELECT 1 FROM regular_payroll_portions ip WHERE ip.business_id=c.business_id AND ip.id=c.allocation_id AND ip.state=\'In Progress\') AND NOT EXISTS(SELECT 1 FROM regular_payroll_active_coverage_v1 ipw WHERE ipw.business_id=c.business_id AND ipw.credit_id=c.allocation_id AND COALESCE(json_extract(ipw.snapshot,\'\$.in_progress_payment\'),0)!=1) THEN COALESCE((SELECT est.minutes FROM regular_payroll_estimates est WHERE est.business_id=c.business_id AND est.task_id=c.task_id AND est.employee_id=c.employee_id),0) ELSE c.actual_minutes END LIMIT 1',
        variables: [business, business, business].map(Variable<String>.new).toList()).get();
      if (invalid.isNotEmpty) {
        throw StateError('Payroll integrity verification failed; existing records were preserved.');
      }
      await db.customStatement("UPDATE payroll_owner_pending_v2 SET state='resolved',reason='' "
        'WHERE business_id=? AND operation IN (SELECT operation_id FROM regular_payroll_payments WHERE business_id=?)',
        [business, business]);
    });
  }
  static bool _same(Map a, Map b) => a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
  Future<void> _insert(String table, Map<String, dynamic> row) => db.customStatement(
    'INSERT INTO $table(${row.keys.join(',')}) VALUES(${row.keys.map((_) => '?').join(',')})', row.values.toList());

  static Future<String> operationFor(Map<String, dynamic> request) {
    final selected = [
      for (final raw in request['selected'] as List? ?? [])
        {for (final key in ['id', 'version', 'hours_hundredths', 'actual_minutes',
            'rate_cents', 'paid_minutes', 'pay_minutes', 'payment_rate_cents',
            'allow_in_progress',
            'payable_minutes',
          ])
          if ((raw as Map).containsKey(key)) key: raw[key]},
    ]..sort((a, b) => (a['id'] as String).compareTo(b['id'] as String));
    return PayrollOwnerLease.digest(jsonEncode({...request, 'selected': selected}));
  }

  Future<String> intent(Map<String, dynamic> request) async {
    await prepare();
    final raw = jsonEncode(request);
    final operation = await operationFor(request);
    if ((await db.customSelect('SELECT operation_id FROM regular_payroll_payments WHERE business_id=? AND operation_id=?',
      variables: [business, operation].map(Variable<String>.new).toList()).get()).isNotEmpty) { return operation; }
    await db.customStatement('INSERT OR IGNORE INTO payroll_owner_pending_v2 VALUES(?,?,?,\'pending\',\'Awaiting current payroll state\')',
      [business, operation, raw]);
    return operation;
  }
  Future<void> resolve(String operation) => db.customStatement(
    "UPDATE payroll_owner_pending_v2 SET state='resolved',reason='' WHERE business_id=? AND operation=?", [business, operation]);
  Future<List<Map<String, dynamic>>> pending() async {
    await prepare();
    return (await db.customSelect("SELECT *,json_extract(request,'\$.employee') AS employee_id FROM payroll_owner_pending_v2 WHERE business_id=? AND state='pending'",
      variables: [Variable(business)]).get()).map((r) => r.data).toList();
  }
}
