import 'invoice_labor_work_summary.dart';

import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:drift/drift.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../local/briskers_local_database.dart';
import 'lan_estimate_repair_groups.dart';
import 'lan_record_inventory.dart';
import 'lan_financial_inventory.dart';
import 'local_document_detail_cache.dart';
import 'local_document_sql_store.dart';
import 'local_estimate_number.dart';
import 'local_job_deletion_v3.dart';
import 'local_job_retirement.dart';
import 'local_job_quarantine.dart';
import 'local_number_allocator.dart';
import 'local_financial_cache.dart' as financial;
import 'recovery_commit_store.dart';

/// A standalone, unconverted estimate can move with its complete saved detail.
class LanStandaloneEstimateCopy {
  const LanStandaloneEstimateCopy(this.db);

  final BriskersLocalDatabase db;

  Future<int?> _cursor(String business) async {
    final row =
        await (db.select(db.localSyncStates)..where(
              (row) =>
                  row.businessId.equals(business) &
                  row.scope.equals('documents') &
                  row.bootstrapped.equals(true),
            ))
            .getSingleOrNull();
    return row?.lastServerCursor;
  }

  static int? _number(Object? value, String kind) {
    if (kind == 'invoice') {
      final digits =
          value?.toString().trim().toUpperCase().replaceFirst(
            RegExp(r'^(?:I-|MB-)'),
            '',
          ) ??
          '';
      return RegExp(r'^\d+$').hasMatch(digits) ? int.tryParse(digits) : null;
    }
    final number = LocalEstimateNumber.existing(value);
    return number == null ? null : int.parse(number.substring(2));
  }

  static bool _eligible(LocalDocument row, String business, String kind) =>
      row.businessId == business &&
      row.kind == kind &&
      (kind == 'estimate' ||
          (const {'open', 'paid', 'closed'}.contains(row.status) &&
              row.jobId != null)) &&
      row.syncState == 'synced' &&
      row.id.isNotEmpty &&
      !row.id.startsWith('local-') &&
      row.customerId != null &&
      !row.converted &&
      (kind == 'estimate'
          ? row.closedAt == null &&
                const {'draft', 'open'}.contains(row.status) &&
                const {null, 'draft', 'open'}.contains(row.displayStatusCode)
          : (row.status == 'closed') == (row.closedAt != null) &&
                (row.status == 'closed' || row.displayStatusCode != 'closed') &&
                const {
                  null,
                  'open',
                  'paid',
                  'closed',
                }.contains(row.displayStatusCode)) &&
      (_number(row.documentNumber, kind) ?? 0) > 0;

  static Map<String, dynamic>? _detail(String? raw, LocalDocument row) {
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic> ||
          data['id'] != row.id ||
          data['kind'] != row.kind ||
          (data['business_id'] != null &&
              data['business_id'] != row.businessId) ||
          data['customer_id'] != row.customerId ||
          data['job_id'] != row.jobId ||
          data['status'] != row.status ||
          !const {
            null,
            'draft',
            'open',
            'paid',
            'closed',
          }.contains(data['display_status_code']) ||
          (row.rowVersion != null && data['row_version'] != row.rowVersion) ||
          _number(data['document_number'], row.kind) !=
              _number(row.documentNumber, row.kind) ||
          data['converted'] == true ||
          data['converted_invoice_id'] != null ||
          data['_local_draft'] == true ||
          data['_server_document_id'] != null ||
          data['signature'] != null ||
          data['signature_url'] != null ||
          data['signed_at'] != null ||
          data['approved_at'] != null ||
          data['declined_at'] != null ||
          data['authorization'] != null ||
          data['authorization_number'] != null ||
          (row.kind != 'invoice' && (data['paid_amount'] ?? 0) != 0) ||
          (data['pending_payment'] ?? 0) != 0 ||
          data['lines'] is! List ||
          (data['lines'] as List).any(
            (line) => line is! Map<String, dynamic>,
          )) {
        return null;
      }
      if (row.status == 'closed' &&
          DateTime.tryParse('${data['closed_at']}')?.millisecondsSinceEpoch !=
              row.closedAt?.millisecondsSinceEpoch) {
        return null;
      }
      if (row.status != 'closed' &&
          (data['closed_at'] != null ||
              data['display_status_code'] == 'closed')) {
        return null;
      }
      if (row.kind == 'invoice' &&
          (num.tryParse('${data['pending_payment']}') != 0 ||
              data['payments'] is! List ||
              data['converted_from_estimate_id'] != null ||
              data['estimate_id'] != null ||
              data['claim_number'] != null ||
              num.tryParse('${data['total_amount']}') != row.total ||
              (data['lines'] as List).any(
                (line) => !const {
                  'part',
                  'labor',
                  'fee',
                  'discount',
                  'supply',
                  'shop_supplies',
                }.contains(line['line_kind']),
              ))) {
        return null;
      }
      return data;
    } on FormatException {
      return null;
    }
  }

  Future<Set<String>> _blocked(String business) async {
    await LocalDocumentSqlStore.ensure(db);
    final prefix = LocalDocumentDetailCache.key(business, '');
    final rows = await db
        .customSelect(
          'SELECT entity_id AS id FROM sync_outbox WHERE business_id=? AND state<>\'done\' '
          'UNION SELECT estimate_id AS id FROM local_estimate_conversion_evidence WHERE business_id=? '
          'UNION SELECT substr(cache_key,?) AS id FROM local_document_detail_deleted '
          'WHERE substr(cache_key,1,?)=?',
          variables: [
            Variable(business),
            Variable(business),
            Variable(prefix.length + 1),
            Variable(prefix.length),
            Variable(prefix),
          ],
        )
        .get();
    final aliases = await db
        .customSelect(
          "SELECT 1 FROM sqlite_master WHERE type='table' "
          "AND name='local_document_identity_aliases'",
        )
        .getSingleOrNull();
    final linkedIds = aliases == null
        ? <QueryRow>[]
        : await db
              .customSelect(
                'SELECT alias_id AS id FROM local_document_identity_aliases WHERE business_id=? '
                'UNION SELECT canonical_id AS id FROM local_document_identity_aliases WHERE business_id=?',
                variables: [Variable(business), Variable(business)],
              )
              .get();
    return {
      ...await LocalJobRetirement.blockedDocumentIds(db, business),
      ...await LocalJobDeletionV3.blockedDocumentIds(db, business),
      for (final row in [...rows, ...linkedIds]) row.read<String>('id'),
    };
  }

  Future<Map<String, String?>> _details(String business, String kind) async {
    final prefix = LocalDocumentDetailCache.key(business, '');
    final rows = await db
        .customSelect(
          "SELECT d.id, c.payload_json FROM local_documents d "
          "JOIN local_document_details c ON c.cache_key=? || d.id "
          "WHERE d.business_id=? AND d.kind=?",
          variables: [Variable(prefix), Variable(business), Variable(kind)],
        )
        .get();
    return {
      for (final row in rows)
        row.read<String>('id'): row.readNullable<String>('payload_json'),
    };
  }

  Future<Map<String, LocalJob>> _matchingJobs(String business) async {
    final blocked = {
      ...await _blocked(business),
      ...await LocalJobRetirement.blockedJobIds(db, business),
      ...await LocalJobDeletionV3.blockedJobIds(db, business),
      ...await LocalJobQuarantine.blockedJobIds(db, business),
    };
    final rows =
        await (db.select(db.localJobs)..where(
              (row) =>
                  row.businessId.equals(business) &
                  row.syncState.equals('synced') &
                  row.accessScope.equals('full'),
            ))
            .get();
    return {
      for (final row in rows)
        if (!row.id.startsWith('local-') && !blocked.contains(row.id))
          row.id: row,
    };
  }

  static String? _jobFingerprint(
    LocalJob? job,
    LocalDocument estimate,
    Map<String, dynamic> detail,
  ) {
    if (job == null ||
        job.customerId != estimate.customerId ||
        job.vehicleId != detail['vehicle_id']) {
      return null;
    }
    return base64UrlEncode(
      const DartSha256().hashSync(utf8.encode(jsonEncode(job.toJson()))).bytes,
    );
  }

  Future<bool> _canCopyInvoiceLabor(
    String business,
    LocalJob? job,
    Map<String, dynamic> detail,
  ) async {
    if (!(detail['lines'] as List).any(
      (line) => isInvoiceLaborLine(line as Map),
    )) {
      return true;
    }
    if (job == null ||
        !job.isUnassigned ||
        job.assignedEmployeeId != null ||
        job.status != 'open') {
      return false;
    }
    final tables = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type='table' AND name IN "
          "('regular_payroll_tasks','regular_payroll_job_lead',"
          "'regular_payroll_shop_task_jobs','local_job_assignments',"
          "'local_job_task_activity_v1','local_job_status_intent_v1')",
        )
        .get();
    for (final table in tables) {
      final name = table.read<String>('name');
      final row = await db
          .customSelect(
            'SELECT 1 FROM $name WHERE business_id=? AND job_id=? LIMIT 1',
            variables: [Variable(business), Variable(job.id)],
          )
          .getSingleOrNull();
      if (row != null) return false;
    }
    final lines = (detail['lines'] as List).cast<Map>();
    final ids = lines.map((line) => line['id']).toSet();
    return ids.length == lines.length &&
        ids.every((id) => id is String && id.trim().isNotEmpty);
  }

  Future<
    ({
      Set<String> blocked,
      List<Map<String, dynamic>> receipts,
      List<Map<String, dynamic>> income,
      Map<String, String> confirmed,
    })?
  >
  _invoiceHistory(String business) async {
    final cache = financial.LocalFinancialCache(database: db);
    final List<Map<String, dynamic>> receipts;
    try {
      receipts = await cache.loadInvoiceReceipts(business, strict: true);
    } on FormatException {
      return null;
    }
    final income = await cache.loadTransactions(
      business,
      direction: 'income',
      includeCachedDetails: true,
    );
    final tables = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type='table' AND name IN "
          "('local_estimate_conversion_evidence','local_invoice_closures',"
          "'local_invoice_closed_receipts','local_finalized_invoice_income','invoice_finalization_intents_v1')",
        )
        .get();
    final blocked = <String>{};
    for (final table in tables) {
      final name = table.read<String>('name');
      final ids = await db
          .customSelect(
            'SELECT DISTINCT invoice_id FROM $name WHERE business_id=?',
            variables: [Variable(business)],
          )
          .get();
      blocked.addAll(ids.map((row) => row.read<String>('invoice_id')));
    }
    return (
      blocked: blocked,
      receipts: receipts,
      income: income,
      confirmed: await cache.loadServerConfirmedTransactions(business),
    );
  }

  static bool _matchesInvoiceHistory(
    LocalDocument row,
    Map<String, dynamic> detail,
    ({
      Set<String> blocked,
      List<Map<String, dynamic>> receipts,
      List<Map<String, dynamic>> income,
      Map<String, String> confirmed,
    })
    history,
  ) {
    if (history.blocked.contains(row.id)) return false;
    final receipts = history.receipts
        .where((receipt) => receipt['invoice_id'] == row.id)
        .toList();
    final income = history.income
        .where((entry) => entry['document_id'] == row.id)
        .toList();
    final payments = detail['payments'] as List;
    final paid = num.tryParse('${detail['paid_amount']}');
    final markedPaid =
        const {'paid', 'closed'}.contains(row.status) ||
        row.displayStatusCode == 'paid';
    if (!markedPaid) {
      return paid == 0 &&
          payments.isEmpty &&
          receipts.isEmpty &&
          income.isEmpty;
    }
    if (paid == null ||
        !paid.isFinite ||
        paid <= 0 ||
        paid != row.total ||
        payments.isEmpty ||
        receipts.length != payments.length ||
        income.length != payments.length) {
      return false;
    }
    final ids = <String>{};
    var paidCents = 0;
    for (final raw in payments) {
      if (raw is! Map) return false;
      final id = raw['id'] ?? raw['payment_id'];
      final amount = num.tryParse('${raw['amount']}');
      if (id is! String ||
          id.isEmpty ||
          !ids.add(id) ||
          amount == null ||
          !amount.isFinite ||
          amount <= 0) {
        return false;
      }
      final matches = receipts.where(
        (r) =>
            r['server_payment_id'] == id &&
            r['receipt_state'] == 'posted' &&
            num.tryParse('${r['amount']}') == amount,
      );
      if (matches.length != 1) return false;
      final receipt = matches.single;
      if (receipt['transaction_id'] is! String ||
          !income.any(
            (entry) =>
                entry['id'] == receipt['transaction_id'] &&
                entry['invoice_payment_id'] == id &&
                num.tryParse('${entry['amount']}') == amount &&
                history.confirmed[entry['id']] ==
                    financial.LocalFinancialCache.serverTransactionSignature(
                      entry,
                    ),
          )) {
        return false;
      }
      paidCents += (amount * 100).round();
    }
    return paidCents == (paid * 100).round();
  }

  Future<bool> verifyInvoiceHistory(
    String business,
    Set<String> ids,
    List<Map<String, dynamic>> sourceReceipts,
  ) async {
    if (ids.isEmpty) return true;
    final history = await _invoiceHistory(business);
    if (history == null) return false;
    final expected = {
      for (final receipt in sourceReceipts)
        if (LanFinancialInventory.receiptEntry(business, receipt, false)
            case final entry?)
          entry.identity: entry.fingerprint,
    };
    final saved = {
      for (final receipt in history.receipts)
        if (ids.contains(receipt['invoice_id']))
          if (LanFinancialInventory.receiptEntry(business, receipt, false)
              case final entry?)
            entry.identity: entry.fingerprint,
    };
    if (expected.length != sourceReceipts.length ||
        expected.length != saved.length ||
        expected.entries.any((entry) => saved[entry.key] != entry.value)) {
      return false;
    }
    final details = await _details(business, 'invoice');
    final rows =
        await (db.select(db.localDocuments)..where(
              (row) =>
                  row.businessId.equals(business) &
                  row.kind.equals('invoice') &
                  row.id.isIn(ids),
            ))
            .get();
    return rows.length == ids.length &&
        rows.every((row) {
          final detail = _detail(details[row.id], row);
          return detail != null && _matchesInvoiceHistory(row, detail, history);
        });
  }

  Future<Map<String, dynamic>?> share(
    String business, {
    String kind = 'estimate',
  }) async {
    final cursor = await _cursor(business);
    if (cursor == null || cursor < 0) return null;
    final blocked = await _blocked(business);
    final history = kind == 'invoice' ? await _invoiceHistory(business) : null;
    if (kind == 'invoice' && history == null) return null;
    final details = await _details(business, kind);
    final docs =
        await (db.select(db.localDocuments)..where(
              (row) => row.businessId.equals(business) & row.kind.equals(kind),
            ))
            .get();
    final counts = <int?, int>{};
    for (final row in docs) {
      counts.update(
        _number(row.documentNumber, kind),
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
    final snapshots = await LanEstimateRepairGroups(db).read(business);
    final records = <Map<String, Object?>>[];
    final groupedRecords = <Map<String, Object?>>[];
    final linkedRecords = <Map<String, Object?>>[];
    final jobs = await _matchingJobs(business);
    for (final row in docs) {
      if (!_eligible(row, business, kind) ||
          blocked.contains(row.id) ||
          counts[_number(row.documentNumber, kind)] != 1) {
        continue;
      }
      final detail = _detail(details[row.id], row);
      if (detail == null) continue;
      final snapshot = snapshots[row.id];
      if (history != null && !_matchesInvoiceHistory(row, detail, history)) {
        continue;
      }
      if (kind == 'invoice' &&
          (snapshot != null ||
              !await _canCopyInvoiceLabor(business, jobs[row.jobId], detail))) {
        continue;
      }
      final record = {'index': row.toJson(), 'detail': details[row.id]};
      if (row.jobId != null) {
        final fingerprint = _jobFingerprint(jobs[row.jobId], row, detail);
        if (fingerprint != null &&
            (snapshot == null ||
                LanEstimateRepairGroups.isComplete(
                  snapshot,
                  detail['lines'] as List,
                ))) {
          linkedRecords.add({
            ...record,
            'jobFingerprint': fingerprint,
            'repairGroups': ?snapshot,
          });
        }
      } else if (snapshot == null) {
        records.add(record);
      } else if (LanEstimateRepairGroups.isComplete(
        snapshot,
        detail['lines'] as List,
      )) {
        groupedRecords.add({...record, 'repairGroups': snapshot});
      }
    }
    // Earlier receivers only read records. Keep grouped estimates separate
    // so those receivers cannot copy an estimate without its repair groups.
    return {
      'cursor': cursor,
      'records': records,
      'groupedRecords': groupedRecords,
      'linkedRecords': linkedRecords,
    };
  }

  Future<int> copyMissing({
    required String business,
    required Object? bundle,
    required Map<String, LocalCustomer> sourceCustomers,
    required Map<String, LocalVehicle> sourceVehicles,
    required Map<String, List<LocalCustomerVehicle>> sourceLinks,
    required Set<String> queuedIds,
    required Set<String> approvedIdentities,
    String kind = 'estimate',
    bool fillMissingDetails = false,
    bool detailsOnly = false,
  }) async {
    if (bundle == null) return 0;
    if (bundle is! Map<String, dynamic> ||
        bundle['cursor'] is! int ||
        bundle['records'] is! List ||
        (bundle.containsKey('groupedRecords') &&
            bundle['groupedRecords'] is! List) ||
        (bundle.containsKey('linkedRecords') &&
            bundle['linkedRecords'] is! List)) {
      throw const FormatException('Invalid estimate copy data.');
    }
    final records = bundle['records'] as List;
    final groupedRecords = bundle['groupedRecords'] as List? ?? const [];
    final linkedRecords = bundle['linkedRecords'] as List? ?? const [];
    final cursor = await _cursor(business);
    if (cursor == null ||
        cursor < 0 ||
        (bundle['cursor'] as int) < cursor ||
        (records.isEmpty && groupedRecords.isEmpty && linkedRecords.isEmpty)) {
      return 0;
    }

    final blocked = await _blocked(business);
    final history = kind == 'invoice' ? await _invoiceHistory(business) : null;
    if (kind == 'invoice' && history == null) return 0;
    final groups = LanEstimateRepairGroups(db);
    final existingGroups = await groups.read(business);
    final prefix = LocalDocumentDetailCache.key(business, '');
    final cached = await db
        .customSelect(
          'SELECT cache_key FROM local_document_details WHERE substr(cache_key,1,?)=?',
          variables: [Variable(prefix.length), Variable(prefix)],
        )
        .get();
    final prefs = await SharedPreferences.getInstance();
    final existingDetails = {
      ...prefs.getKeys(),
      for (final row in cached) row.read<String>('cache_key'),
    };
    final existing = {
      for (final row in await db.select(db.localDocuments).get()) row.id: row,
    };
    final numbers = await LocalNumberAllocator(db)
        .occupiedNumbers(business, kind);
    final ids = <String>{};
    final sourceNumbers = <int>{};
    var copied = 0;
    final jobs = linkedRecords.isEmpty
        ? const <String, LocalJob>{}
        : await _matchingJobs(business);
    for (final (raw, grouped, linked) in [
      for (final raw in records) (raw, false, false),
      for (final raw in groupedRecords) (raw, true, false),
      for (final raw in linkedRecords) (raw, false, true),
    ]) {
      if (raw is! Map<String, dynamic> ||
          raw['index'] is! Map<String, dynamic> ||
          raw['detail'] is! String) {
        throw const FormatException('Invalid LAN estimate.');
      }
      final row = LocalDocument.fromJson(raw['index'] as Map<String, dynamic>);
      final serialized = raw['detail'] as String;
      final detail = _detail(serialized, row);
      if (!_eligible(row, business, kind) ||
          detail == null ||
          !ids.add(row.id)) {
        throw const FormatException('Invalid or duplicate LAN estimate.');
      }
      final snapshot = raw['repairGroups'];
      final hasGroups = grouped || (linked && raw.containsKey('repairGroups'));
      if (kind == 'invoice' && (hasGroups || !linked)) {
        throw const FormatException('Invalid LAN unpaid invoice.');
      }
      if (hasGroups
          ? !LanEstimateRepairGroups.isComplete(
              snapshot,
              detail['lines'] as List,
            )
          : raw.containsKey('repairGroups')) {
        throw const FormatException('Invalid LAN estimate repair groups.');
      }
      if (linked != (row.jobId != null) ||
          (linked && raw['jobFingerprint'] is! String)) {
        throw const FormatException('Invalid LAN estimate job link.');
      }
      final number = _number(row.documentNumber, kind)!;
      if (!sourceNumbers.add(number)) {
        throw const FormatException('Duplicate LAN estimate number.');
      }
      final key = LocalDocumentDetailCache.key(business, row.id);
      final savedIndex = existing[row.id];
      final fillDetail =
          (fillMissingDetails || detailsOnly) && savedIndex == row;
      if (!approvedIdentities.contains(
            LanRecordInventory.recordIdentity(business, kind, row.id),
          ) ||
          blocked.contains(row.id) ||
          ((detailsOnly || savedIndex != null) && !fillDetail) ||
          existingGroups.containsKey(row.id) ||
          existingDetails.contains(key) ||
          (!fillDetail && numbers.contains(number)) ||
          await RecoveryCommitStore.isOriginal(db, business, row.id) ||
          await RecoveryCommitStore.snapshot(db, business, row.id) != null) {
        continue;
      }

      if (linked &&
          _jobFingerprint(jobs[row.jobId], row, detail) !=
              raw['jobFingerprint']) {
        continue;
      }
      if (history != null && !_matchesInvoiceHistory(row, detail, history)) {
        continue;
      }
      if (kind == 'invoice' &&
          !await _canCopyInvoiceLabor(business, jobs[row.jobId], detail)) {
        continue;
      }
      final customer = sourceCustomers[row.customerId];
      if (customer == null || queuedIds.contains(customer.id)) continue;
      final savedCustomer = await (db.select(
        db.localCustomers,
      )..where((row) => row.id.equals(customer.id))).getSingleOrNull();
      if (savedCustomer != customer) continue;
      final vehicleId = detail['vehicle_id'];
      if (vehicleId != null) {
        final vehicle = sourceVehicles[vehicleId];
        if (vehicle == null || queuedIds.contains(vehicle.id)) continue;
        final originalLinks = sourceLinks[vehicle.id];
        if (originalLinks?.length != 1 ||
            originalLinks!.single.customerId != customer.id) {
          continue;
        }
        final savedVehicle = await (db.select(
          db.localVehicles,
        )..where((row) => row.id.equals(vehicle.id))).getSingleOrNull();
        final savedLinks =
            await (db.select(db.localCustomerVehicles)..where(
                  (row) =>
                      row.businessId.equals(business) &
                      row.vehicleId.equals(vehicle.id),
                ))
                .get();
        if (savedVehicle != vehicle ||
            savedLinks.length != 1 ||
            savedLinks.single.customerId != customer.id) {
          continue;
        }
      }

      if (!fillDetail) await db.into(db.localDocuments).insert(row);
      await db.customStatement(
        'INSERT INTO local_document_details VALUES (?,?)',
        [key, serialized],
      );
      if (hasGroups) await groups.insert(business, row.id, snapshot as Map);
      numbers.add(number);
      copied++;
    }
    return copied;
  }
}
