import 'local_invoice_write_off.dart';
import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/owner_report_models.dart';
import '../core/owner_report_payment_merge.dart';
import '../local/briskers_local_database.dart' hide LocalFinancialCache;
import '../local/local_database_provider.dart';
import 'device_owner_authorization.dart';
import 'invoice_payment_feed.dart';
import 'local_document_sql_store.dart';
import 'local_financial_cache.dart';
import 'local_financial_totals_journal.dart';
import 'local_invoice_closure.dart';
import 'local_job_retirement.dart';
import 'offline_invoice_payment_ledger.dart';
import 'recovery_commit_store.dart';

/// Reports read the local database in a single consistent transaction.
/// Explicit Owner matches save report metadata in a separate local table.
class LocalOwnerReports {
  LocalOwnerReports({BriskersLocalDatabase? database}) : db = database ?? localDatabase;
  final BriskersLocalDatabase db;

  Stream<void> changes() => db.ownerReportDataUpdates().map((_) {});

  Future<int> revision() async =>
      (await db.customSelect('SELECT total_changes() AS revision').getSingle())
          .read<int>('revision');

  Future<OwnerLaborProfile?> ownerLaborProfile(String business) async {
    final table = await db.customSelect(
      "SELECT name FROM sqlite_master WHERE name='owner_report_labor_profile_v1'",
    ).getSingleOrNull();
    return table == null ? null : _readOwnerLaborProfile(business);
  }

  Future<OwnerLaborProfile?> _readOwnerLaborProfile(String business) async {
    final row = await db.customSelect(
      'SELECT employee_id, rate_cents, linked_on FROM owner_report_labor_profile_v1 '
      'WHERE business_id=?',
      variables: [Variable(business)],
    ).getSingleOrNull();
    if (row == null) return null;
    final linkedOn = DateTime.tryParse(row.read<String>('linked_on'));
    return linkedOn == null ? null : (employeeId: row.read<String>('employee_id'),
        rateCents: row.read<int>('rate_cents'), linkedOn: linkedOn);
  }

  Future<void> saveOwnerLaborProfile(
    String business,
    String employeeId,
    int rateCents, {
    required void Function() assertOwnerGrant,
  }) async {
    if (business.isEmpty || employeeId.isEmpty || rateCents <= 0 ||
        rateCents > 0x7fffffff) {
      throw ArgumentError('Enter a valid hourly rate.');
    }
    final linkedOn = DateTime.now().toIso8601String();
    await db.transaction(() async {
      assertOwnerGrant();
      await db.customStatement("""
        CREATE TABLE IF NOT EXISTS owner_report_labor_profile_v1 (
          business_id TEXT PRIMARY KEY,
          employee_id TEXT NOT NULL,
          rate_cents INTEGER NOT NULL CHECK(rate_cents > 0),
          linked_on TEXT NOT NULL
        )
      """);
      assertOwnerGrant();
      await db.customStatement("""
        INSERT INTO owner_report_labor_profile_v1
          (business_id, employee_id, rate_cents, linked_on)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(business_id) DO UPDATE SET
          linked_on=CASE WHEN owner_report_labor_profile_v1.employee_id=excluded.employee_id
            THEN owner_report_labor_profile_v1.linked_on ELSE excluded.linked_on END,
          employee_id=excluded.employee_id, rate_cents=excluded.rate_cents
      """, [business, employeeId, rateCents, linkedOn]);
    });
  }

  Future<void> _ensureOwnerLaborEstimates() => db.customStatement("""
    CREATE TABLE IF NOT EXISTS owner_report_labor_estimates_v1 (
      business_id TEXT NOT NULL,
      invoice_id TEXT NOT NULL,
      line_id TEXT NOT NULL,
      allocation_id TEXT,
      minutes INTEGER NOT NULL CHECK(minutes > 0),
      PRIMARY KEY (business_id, invoice_id, line_id)
    )
  """);

  Future<void> saveOwnerLaborEstimate(
    String business,
    String invoiceId,
    String lineId,
    OwnerLaborEstimate? estimate, {
    required bool Function() isCurrentOwner,
  }) async {
    if (business.isEmpty || invoiceId.isEmpty || lineId.isEmpty ||
        (estimate != null && (estimate.minutes <= 0 || estimate.minutes > 0x7fffffff))) {
      throw ArgumentError('Enter valid owner labor hours.');
    }
    await db.transaction(() async {
      if (!isCurrentOwner()) throw StateError('Owner access is required.');
      await _ensureOwnerLaborEstimates();
      if (!isCurrentOwner()) throw StateError('Owner access is required.');
      if (estimate == null) {
        await db.customStatement(
          'DELETE FROM owner_report_labor_estimates_v1 '
          'WHERE business_id=? AND invoice_id=? AND line_id=?',
          [business, invoiceId, lineId],
        );
      } else {
        await db.customStatement("""
          INSERT INTO owner_report_labor_estimates_v1
            (business_id, invoice_id, line_id, allocation_id, minutes)
          VALUES (?, ?, ?, ?, ?)
          ON CONFLICT(business_id, invoice_id, line_id) DO UPDATE SET
            allocation_id=excluded.allocation_id, minutes=excluded.minutes
        """, [business, invoiceId, lineId, estimate.allocationId, estimate.minutes]);
      }
    });
  }

  Future<int> saveHistoricalOwnerLabor(
    String business,
    OwnerLaborProfile profile,
    List<OwnerLaborMatch> reviewed, {
    required bool Function() isCurrentOwner,
  }) async {
    if (!isCurrentOwner()) throw StateError('Owner access is required.');
    // Revalidate against current assignments and payment coverage before writing.
    return db.transaction(() async {
      final data = await load(business, isOwner: isCurrentOwner());
      if (data.ownerLaborProfile != profile) {
        throw StateError('Review the owner labor matches again.');
      }
      final allowed = {
        for (final match in data.historicalOwnerLabor.ready)
          (match.invoice['id'], match.lineId): match.estimate,
      };
      await _ensureOwnerLaborEstimates();
      var saved = 0;
      for (final match in reviewed) {
        if (!isCurrentOwner()) throw StateError('Owner access is required.');
        final invoiceId = match.invoice['id'].toString();
        if (allowed[(invoiceId, match.lineId)] != match.estimate) continue;
        saved += await db.customUpdate("""
          INSERT OR IGNORE INTO owner_report_labor_estimates_v1
            (business_id, invoice_id, line_id, allocation_id, minutes)
          VALUES (?, ?, ?, ?, ?)
        """, variables: [Variable(business), Variable(invoiceId),
          Variable(match.lineId), Variable(match.estimate.allocationId!),
          Variable(match.estimate.minutes)]);
      }
      if (saved > 0) {
        db.notifyUpdates({const TableUpdate('owner_report_labor_estimates_v1')});
      }
      return saved;
    });
  }

  Future<void> authorizePaymentMatch(
    String business,
    ReportPaymentMatch match, {
    required bool confirm,
    required bool Function() isCurrentOwner,
  }) async {
    if (!isCurrentOwner()) throw StateError('Owner access is required.');
    final owner = DeviceOwnerAuthorization.instance;
    final grant = await owner.authority.authorizeSession(business);
    await setPaymentMatch(
      business, match, confirm: confirm, ownerId: grant.actorId,
      assertAuthorized: () {
        if (!isCurrentOwner()) {
          throw StateError('The report account changed. Open the report again.');
        }
        grant.assertValid(business, owner.currentIdentity()?.actorId ?? '');
      },
    );
  }

  Future<void> setPaymentMatch(
    String business,
    ReportPaymentMatch match, {
    required bool confirm,
    required String ownerId,
    required void Function() assertAuthorized,
  }) async {
    assertAuthorized();
    await db.transaction(() async {
      final snapshot = await load(business, isOwner: true);
      final field = confirm
          ? '_report_payment_match_candidate'
          : '_report_confirmed_payment_match';
      if (!snapshot.transactions.any((row) => row[field] == match)) {
        throw StateError('The saved receipt or ledger entry changed. Refresh the report and review it again.');
      }
      await db.customStatement('''
        CREATE TABLE IF NOT EXISTS owner_report_payment_matches_v1 (
          business_id TEXT NOT NULL,
          invoice_id TEXT NOT NULL,
          receipt_id TEXT NOT NULL,
          transaction_id TEXT NOT NULL,
          payment_date TEXT NOT NULL,
          receipt_cents INTEGER NOT NULL,
          ledger_cents INTEGER NOT NULL,
          owner_id TEXT NOT NULL,
          confirmed_at TEXT NOT NULL,
          PRIMARY KEY (business_id, invoice_id, receipt_id),
          UNIQUE (business_id, transaction_id)
        )
      ''');
      assertAuthorized();
      if (confirm) {
        // An active match cannot be a candidate. Remove only stale metadata
        // for this receipt or ledger entry before saving the newly reviewed pair.
        await db.customStatement('''
          DELETE FROM owner_report_payment_matches_v1
          WHERE business_id=? AND ((invoice_id=? AND receipt_id=?) OR transaction_id=?)
        ''', [business, match.invoiceId, match.receiptId, match.transactionId]);
        await db.customStatement('''
          INSERT INTO owner_report_payment_matches_v1 (
            business_id, invoice_id, receipt_id, transaction_id, payment_date,
            receipt_cents, ledger_cents, owner_id, confirmed_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ''', [
          business, match.invoiceId, match.receiptId, match.transactionId,
          match.date, match.receiptCents, match.ledgerCents, ownerId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
      } else {
        await db.customStatement('''
          DELETE FROM owner_report_payment_matches_v1
          WHERE business_id=? AND invoice_id=? AND receipt_id=? AND transaction_id=?
        ''', [business, match.invoiceId, match.receiptId, match.transactionId]);
      }
      assertAuthorized();
    });
  }

  Future<OwnerReportData> load(String business, {required bool isOwner}) async {
    if (!isOwner || business.isEmpty) throw StateError('Owner access is required.');
    await LocalDocumentSqlStore.ensure(db);
    await RecoveryCommitStore.ensure(db);
    final blockedJobs = await LocalJobRetirement.blockedJobIds(db, business);
    final blockedDocuments = await LocalJobRetirement.blockedDocumentIds(db, business);
    final preferences = await SharedPreferences.getInstance();
    final legacyDetails = <String, String>{
      for (final key in preferences.getKeys().where((k) => k.startsWith('briskers_document_detail_${business}_')))
        if (preferences.get(key) is String) key: preferences.getString(key)!,
    };
    return db.transaction(() async {
      final names = (await db.customSelect("SELECT name FROM sqlite_master WHERE type IN ('table','view')").get())
          .map((r) => r.read<String>('name')).toSet();
      final aliases = names.contains('local_document_identity_aliases')
          ? await db.customSelect('SELECT a.alias_id,a.canonical_id,ad.job_id AS alias_job,d.job_id AS canonical_job FROM local_document_identity_aliases a JOIN local_documents d '
              'ON d.business_id=a.business_id AND d.id=a.canonical_id '
              'JOIN local_documents ad ON ad.business_id=a.business_id AND ad.id=a.alias_id '
              "WHERE a.business_id=? AND d.kind='invoice' AND ad.kind='invoice'", variables: [Variable(business)]).get()
          : <QueryRow>[];
      final recoveryAliases = await db.customSelect(
        'SELECT local_invoice_id,server_invoice_id FROM recovery_commits WHERE business_id=?',
        variables: [Variable(business)]).get();
      final invoiceAliases = <String, String>{
        for (final alias in aliases) alias.read<String>('alias_id'): alias.read<String>('canonical_id'),
        for (final alias in recoveryAliases) alias.read<String>('local_invoice_id'): alias.read<String>('server_invoice_id'),
      };
      final aliasIds = aliases.map((r) => r.read<String>('alias_id')).toSet();
      final source = await db.customSelect('''
        SELECT d.*,c.display_name AS customer_name,l.cache_key AS detail_key,
          CASE WHEN r.document_id IS NOT NULL THEN r.payload_json ELSE l.payload_json END AS detail_json,
          r.document_id AS recovery_id
        FROM local_documents d
        LEFT JOIN local_customers c ON c.business_id=d.business_id AND c.id=d.customer_id
        LEFT JOIN local_document_details l ON l.cache_key='briskers_document_detail_' || d.business_id || '_' || d.id
        LEFT JOIN recovery_document_cache r ON r.business_id=d.business_id AND r.document_id=d.id
        WHERE d.business_id=? AND d.kind='invoice' AND NOT EXISTS (
          SELECT 1 FROM recovery_commits rc WHERE rc.business_id=d.business_id AND rc.local_invoice_id=d.id
        ) AND NOT EXISTS (
          SELECT 1 FROM local_document_detail_deleted x
          WHERE x.cache_key='briskers_document_detail_' || d.business_id || '_' || d.id)
      ''', variables: [Variable(business)]).get();
      final issues = <String>{};
      final documents = <ReportRow>[];
      final queued = <String, List<ReportRow>>{};
      for (final row in await db.customSelect("SELECT entity_id,payload_json FROM sync_outbox WHERE business_id=? "
          "AND entity_type='invoice_payment_received' AND (state IN ('pending','inflight') OR "
          "(state='conflict' AND last_error='Owner recovery payment preserved; sync disabled')) ORDER BY id",
          variables: [Variable(business)]).get()) {
        try {
          (queued[row.read<String>('entity_id')] ??= []).add(Map<String, dynamic>.from(jsonDecode(row.read<String>('payload_json')) as Map));
        } catch (_) { issues.add('A saved payment needs review.'); }
      }
      for (final row in source) {
        final index = row.data;
        final id = row.read<String>('id');
        if (blockedDocuments.contains(id) || blockedJobs.contains(index['job_id']) || aliasIds.contains(id)) continue;
        if (row.data['recovery_id'] != null && row.data['detail_json'] == null) continue;
        ReportRow detail = {};
        try {
          final saved = row.readNullable<String>('detail_json') ??
            (row.data['recovery_id'] == null && row.data['detail_key'] == null ? legacyDetails['briskers_document_detail_${business}_$id'] : null);
          final decoded = jsonDecode(saved ?? 'null');
          if (decoded is Map && decoded['id'] == id && decoded['kind'] == 'invoice' &&
              (decoded['business_id'] == null || decoded['business_id'] == business)) {
            detail = Map<String, dynamic>.from(decoded);
          }
        } catch (_) { issues.add('Some saved invoice details could not be read.'); }
        final detailNumber = detail['document_number']?.toString().trim() ?? '';
        final indexNumber = index['document_number']?.toString().trim() ?? '';
        final documentNumber = indexNumber.isNotEmpty &&
                (detailNumber.isEmpty ||
                 (index['sync_state'] == 'pending' && index['recovery_id'] == null))
            ? indexNumber : detailNumber;
        final doc = <String, dynamic>{...index, ...detail, 'id': id, 'kind': 'invoice', 'business_id': business,
          'document_number': documentNumber,
          'total_amount': detail['total_amount'] ?? index['total'],
          'customer_name': index['customer_name'] ?? detail['customer_name'] ?? 'Customer'}..remove('detail_json')..remove('detail_key');
        final projected = OfflineInvoicePaymentLedger.projectPendingPayments(doc, queued[id] ?? const []);
        final paid = reportCents(projected['paid_amount']) ?? 0;
        final pending = reportCents(projected['pending_payment']) ?? 0;
        doc['_received_cents'] = paid + pending;
        doc['_balance_known'] = projected['_payment_reconciliation_required'] != true && detail['paid_amount'] != null;
        documents.add(doc);
      }
      final invoices = await LocalInvoiceClosureStore(db).projectRows(business, documents);
      await LocalInvoiceWriteOff(db).project(business, invoices);
      // A saved close proof records verified coverage, without inventing receipt dates.
      if (names.contains('local_invoice_closures')) {
        final closureRows = await db.customSelect(
          'SELECT invoice_id,payload FROM local_invoice_closures WHERE business_id=? AND reopened_at IS NULL',
          variables: [Variable(business)]).get();
        final byId = {for (final invoice in invoices) invoice['id']: invoice};
        for (final row in closureRows) {
          try {
            final proof = jsonDecode(row.read<String>('payload')) as Map;
            final invoice = byId[row.read<String>('invoice_id')];
            if (invoice == null) { continue; }
            final gross = reportCents(invoice['total_amount']);
            final paid = proof['paid_cents'];
            if (gross != null && proof['total_cents'] == gross && paid is int && paid >= gross) {
              invoice['_verified_closed_paid_cents'] = paid;
            }
          } catch (_) { issues.add('A saved invoice closure needs review.'); }
        }
      }
      final redundantJobs = aliases.where((r) => r.data['alias_job'] != r.data['canonical_job'])
          .map((r) => r.data['alias_job']).whereType<String>().where((id) =>
            !invoices.any((d) => d['job_id'] == id)).toSet();
      final jobs = (await db.customSelect('SELECT * FROM local_jobs WHERE business_id=?', variables: [Variable(business)]).get())
          .map((r) => r.data).where((r) => !blockedJobs.contains(r['id']) && !redundantJobs.contains(r['id'])).toList();
      final cache = LocalFinancialCache(database: db);
      final invalidFinancial = await db.customSelect(
        "SELECT 1 FROM local_financial_cache WHERE business_id=? AND "
        "(cache_key IN ('transactions_snapshot','invoice_receipts_v1') OR cache_key GLOB 'transaction_detail_*') "
        "AND (NOT json_valid(payload_json) OR CASE WHEN json_valid(payload_json) THEN json_type(payload_json) <> CASE WHEN cache_key GLOB 'transaction_detail_*' THEN 'object' ELSE 'array' END ELSE 0 END) LIMIT 1",
        variables: [Variable(business)]).get();
      if (invalidFinancial.isNotEmpty) issues.add('Saved financial records could not be read.');
      bool inScope(ReportRow r) => r['business_id'] == null || r['business_id'] == business;
      final ledger = await LocalFinancialTotalsJournal(database: db).overlayCachedRows(business,
          await cache.loadTransactions(business, includeCachedDetails: true));
      // This journal contribution is represented by finalizedIncome in the
      // receipt feed. Adding it a second time would double-count local cash.
      final receipts = (await InvoicePaymentFeed(database: db, cache: cache).load(business)).where(inScope).toList();
      final numbersByInvoice = <String, Set<String>>{};
      final invoiceIdsByNumber = <String, Set<String>>{};
      String? canonicalInvoice(Object? value) {
        final id = value?.toString();
        return invoiceAliases[id] ?? id;
      }
      for (final doc in invoices) {
        final id = doc['id']?.toString();
        final number = doc['document_number']?.toString().trim() ?? '';
        if (id != null && number.isNotEmpty) {
          (invoiceIdsByNumber[number] ??= {}).add(id);
        }
      }
      for (final row in [
        ...receipts,
        ...ledger.where((row) => inScope(row) && row['direction'] == 'income'),
      ]) {
        final invoice = canonicalInvoice(row['invoice_id']);
        final document = canonicalInvoice(row['document_id']);
        if (invoice != null && document != null && invoice != document) continue;
        final id = invoice ?? document;
        final number = row['document_number']?.toString().trim() ?? '';
        if (id != null && number.isNotEmpty) {
          (numbersByInvoice[id] ??= {}).add(number);
          (invoiceIdsByNumber[number] ??= {}).add(id);
        }
      }
      for (final doc in invoices) {
        final numbers = numbersByInvoice[doc['id']];
        if ((doc['document_number']?.toString().trim().isEmpty ?? true) &&
            numbers != null && numbers.length == 1 &&
            invoiceIdsByNumber[numbers.single]?.length == 1) {
          doc['document_number'] = numbers.single;
        }
      }
      final localNewOperations = {for(final batch in queued.values) for(final p in batch)
        if(p['replay_attempted']!=true && p['operation_id']!=null) p['operation_id'].toString()};
      final closedReceiptCents = <String, Map<String, int>>{};
      if (names.containsAll({'local_invoice_closures', 'local_invoice_closed_receipts'})) {
        final rows = await db.customSelect('''
          SELECT r.invoice_id, r.receipt_id, r.amount_cents
          FROM local_invoice_closed_receipts r
          JOIN local_invoice_closures c
            ON c.business_id = r.business_id AND c.invoice_id = r.invoice_id
          WHERE r.business_id = ? AND c.reopened_at IS NULL
        ''', variables: [Variable(business)]).get();
        for (final row in rows) {
          final invoiceId = row.read<String>('invoice_id');
          (closedReceiptCents[invoiceId] ??= {})[row.read<String>('receipt_id')] =
              row.read<int>('amount_cents');
        }
      }
      final confirmedMatches = <ReportPaymentMatch>{
        if (names.contains('owner_report_payment_matches_v1'))
          for (final row in await db.customSelect(
            'SELECT * FROM owner_report_payment_matches_v1 WHERE business_id=?',
            variables: [Variable(business)],
          ).get())
            (
              invoiceId: row.read<String>('invoice_id'),
              receiptId: row.read<String>('receipt_id'),
              transactionId: row.read<String>('transaction_id'),
              date: row.read<String>('payment_date'),
              receiptCents: row.read<int>('receipt_cents'),
              ledgerCents: row.read<int>('ledger_cents'),
            ),
      };
      final financial = OwnerReportPaymentMerge.combine(
        financial: ledger.where((r) => inScope(r) && r['locally_finalized_invoice_receipt'] != true).toList(),
        receipts: [for(final r in receipts) {...r, if(localNewOperations.contains(r['operation_id'])) '_report_new_local_receipt':true}],
        invoices: invoices, aliases: invoiceAliases, confirmedMatches: confirmedMatches,
        closedReceiptCents: closedReceiptCents);
      final receiptsByInvoice = <String, int>{};
      for (final r in receipts) {
        final rawId = r['invoice_id']?.toString();
        final id = invoiceAliases[rawId] ?? rawId;
        if (id != null) receiptsByInvoice[id] = (receiptsByInvoice[id] ?? 0) + (reportCents(r['amount']) ?? 0);
      }
      for (final doc in invoices) {
        doc['_received_cents'] = math.max(reportInt(doc['_received_cents']), receiptsByInvoice[doc['id']] ?? 0);
      }
      List<ReportRow> expenses;
      try { expenses = await cache.loadLinkedExpenses(business, failOnUnreadable: true) ?? []; }
      catch (_) { expenses = []; issues.add('Job expenses could not be read.'); }
      final labor = <ReportRow>[];
      if (names.containsAll({'local_mechanic_work_credits_v1', 'regular_payroll_task_sources'})) {
        final coverage = names.contains('regular_payroll_active_coverage_v1') ? 'regular_payroll_active_coverage_v1'
            : names.contains('regular_payroll_work_coverage') ? 'regular_payroll_work_coverage' : null;
        final reversalFilter = coverage == 'regular_payroll_work_coverage' && names.contains('regular_payroll_reversals_v1')
          ? ' AND NOT EXISTS (SELECT 1 FROM regular_payroll_reversals_v1 r WHERE r.business_id=w.business_id AND r.operation_id=w.operation_id)' : '';
        final estimated = names.contains('regular_payroll_estimates');
        final meta = names.contains('regular_payroll_assignment_meta');
        final employeeRates = names.contains('regular_payroll_employees');
        final priorPaid = names.contains('regular_payroll_owner_prior_paid_v1');
        final rows = await db.customSelect('SELECT c.*,s.line_id AS source_line_id,s.invoice_id,s.active AS source_active,'
          '${estimated ? 'COALESCE(e.minutes,0)' : '0'} AS estimated_minutes,'
          '${meta ? 'COALESCE(m.active,1)' : '1'} AS assignment_active,'
          '${employeeRates ? 'staff.rate' : 'NULL'} AS saved_employee_rate_cents,'
          '${employeeRates ? 'staff.name' : 'NULL'} AS saved_employee_name,'
          '${priorPaid ? 'EXISTS(SELECT 1 FROM regular_payroll_owner_prior_paid_v1 h WHERE h.business_id=c.business_id AND h.allocation_id=c.allocation_id)' : '0'} AS owner_prior_paid,'
          '${coverage == null ? '0' : '(SELECT COALESCE(SUM(w.amount),0) FROM $coverage w WHERE w.business_id=c.business_id AND w.credit_id=c.allocation_id$reversalFilter)'} AS paid_cents,'
          '${coverage == null ? '0' : '(SELECT COALESCE(SUM(w.minutes),0) FROM $coverage w WHERE w.business_id=c.business_id AND w.credit_id=c.allocation_id$reversalFilter)'} AS paid_minutes '
          'FROM local_mechanic_work_credits_v1 c '
          'LEFT JOIN regular_payroll_task_sources s ON s.business_id=c.business_id AND s.task_id=c.task_id '
          '${estimated ? 'LEFT JOIN regular_payroll_estimates e ON e.business_id=c.business_id AND e.task_id=c.task_id AND e.employee_id=c.employee_id ' : ''}'
          '${meta ? 'LEFT JOIN regular_payroll_assignment_meta m ON m.business_id=c.business_id AND m.task_id=c.task_id AND m.employee_id=c.employee_id ' : ''}'
          '${employeeRates ? 'LEFT JOIN regular_payroll_employees staff ON staff.business_id=c.business_id AND staff.id=c.employee_id ' : ''}'
          'WHERE c.business_id=?', variables: [Variable(business)]).get();
        for (final r in rows) {
          if (blockedJobs.contains(r.data['job_id'])) continue;
          labor.add({...r.data,
            if (r.data['assignment_active'] == 0) 'source_active': 0,
            if (aliasIds.contains(r.data['invoice_id'])) 'duplicate_of_task_id': r.data['task_id'],
          });
        }
      }
      final estimates = <(String, String), OwnerLaborEstimate>{};
      if (names.contains('owner_report_labor_estimates_v1')) {
        final rows = await db.customSelect(
          'SELECT invoice_id, line_id, allocation_id, minutes '
          'FROM owner_report_labor_estimates_v1 WHERE business_id=?',
          variables: [Variable(business)],
        ).get();
        for (final row in rows) {
          estimates[(row.read<String>('invoice_id'), row.read<String>('line_id'))] =
              (allocationId: row.readNullable<String>('allocation_id'),
                minutes: row.read<int>('minutes'));
        }
      }
      return OwnerReportData(business: business, invoices: invoices, transactions: financial,
        jobs: jobs, expenses: expenses, labor: labor, readIssues: issues.toList(),
        ownerLaborEstimates: estimates,
        ownerLaborProfile: names.contains('owner_report_labor_profile_v1')
            ? await _readOwnerLaborProfile(business) : null);
    });
  }
}
