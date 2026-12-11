import 'local_document_identity.dart';
import 'dart:convert';
import '../core/invoice_attention_projection.dart';
import 'local_estimate_conversion.dart';
import 'local_document_sql_store.dart';
import 'local_estimate_number.dart';
import 'local_invoice_closure.dart';
import 'package:drift/drift.dart';

import '../core/document_presentation.dart';
import 'invoice_payment_feed.dart';

import '../local/briskers_local_database.dart';
import '../local/local_database_provider.dart';
import 'local_document_detail_cache.dart';
import 'local_job_retirement.dart';

/// Shared read-only predicate for the dock badge and the document list.
bool invoiceNeedsPayment(Map<String, dynamic> document, {num receipts = 0}) {
  if ((document['kind']?.toString() ?? 'invoice') != 'invoice') return false;
  final row = Map<String, dynamic>.from(document);
  if (row['_local_snapshot'] == true) {
    row.remove('paid_amount');
    row.remove('pending_payment');
  }
  final display = DocumentPresentation(row);
  if (display.isVoid || display.isClosed || display.fullyCovered) return false;
  final total = num.tryParse((row['total_amount'] ?? row['total'])?.toString() ?? '');
  if (total == null || total <= 0 || !total.isFinite) return true;
  return receipts + 0.005 < total;
}

Map<String, num> invoiceRecordedReceiptTotals(Iterable<Map<String, dynamic>> receipts) {
  final amounts = <String, num>{};
  for (final row in receipts) {
    final id = row['invoice_id']?.toString() ?? '';
    final amount = num.tryParse(row['amount']?.toString() ?? '');
    if (id.isEmpty || amount == null || !amount.isFinite || amount <= 0) continue;
    amounts[id] = (amounts[id] ?? 0) + amount;
  }
  return amounts;
}

class LocalDocumentRepository {
  LocalDocumentRepository({BriskersLocalDatabase? database})
    : _database = database ?? localDatabase;

  final BriskersLocalDatabase _database;
  BriskersLocalDatabase get database => _database;

  // Estimates and accounting are retained. A retired Job only hides invoices;
  // an exact invoice tombstone also applies after a stale reassignment response.
  static String _visibleDocumentSql(String alias) =>
      """
    NOT EXISTS (SELECT 1 FROM local_document_detail_deleted x
      WHERE x.cache_key='briskers_document_detail_' || $alias.business_id || '_' || $alias.id)
    AND NOT EXISTS (SELECT 1 FROM local_document_identity_aliases a
      WHERE a.business_id=$alias.business_id AND a.alias_id=$alias.id
        AND EXISTS (SELECT 1 FROM local_documents original
          WHERE original.business_id=a.business_id AND original.id=a.canonical_id))
    AND NOT EXISTS (SELECT 1 FROM owner_recovery_aliases a
      WHERE a.business_id = $alias.business_id
        AND a.server_invoice_id = $alias.id
        AND a.local_invoice_id <> $alias.id
        AND EXISTS (SELECT 1 FROM local_documents original
          WHERE original.business_id=a.business_id AND original.id=a.local_invoice_id))
    AND NOT EXISTS (SELECT 1 FROM local_job_retirement_entities r
      WHERE r.business_id = $alias.business_id
        AND r.state IN ('pending','accepted','locally_cancelled')
        AND ((r.entity_kind = 'invoice' AND r.entity_id = $alias.id)
          OR ($alias.kind = 'invoice' AND r.entity_kind = 'job'
            AND r.entity_id = $alias.job_id)))
  """;

  Future<void> _ensureRecoveryAliasTable() async {
    await LocalDocumentIdentity(_database).prepare();
    await _database.customStatement(
      """CREATE TABLE IF NOT EXISTS owner_recovery_aliases (
        business_id TEXT NOT NULL,
        local_invoice_id TEXT NOT NULL,
        server_invoice_id TEXT NOT NULL,
        server_job_id TEXT NOT NULL,
        payment_operation_id TEXT NOT NULL,
        invoice_number TEXT NOT NULL,
        job_number TEXT NOT NULL,
        total_cents INTEGER NOT NULL,
        payment_cents INTEGER NOT NULL,
        created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
        PRIMARY KEY (business_id,local_invoice_id),
        UNIQUE (business_id,server_invoice_id),
        UNIQUE (business_id,payment_operation_id)
      )""",
    );
  }

  // Capture complete deletion fences once per atomic writer transaction.
  // Rechecking them for every document caused thousands of SQLite round trips
  // during a full automatic document-index refresh.
  Future<({Set<String> documents, Set<String> jobs})> _retirementFences(
    String businessId,
  ) async {
    await LocalJobRetirement.ensureSchema(_database);
    await _ensureRecoveryAliasTable();
    return (
      documents: {
        ...await LocalJobRetirement.blockedDocumentIds(_database, businessId),
        ...await deletedEstimateIds(businessId),
      },
      jobs: await LocalJobRetirement.blockedJobIds(_database, businessId),
    );
  }

  static bool _serverDocumentBlocked(
    Map<String, dynamic> document, {
    required Set<String> blockedDocuments,
    required Set<String> blockedJobs,
  }) {
    final id = document['id']?.toString() ?? '';
    if (blockedDocuments.contains(id)) return true;
    final jobId = document['job_id']?.toString() ?? '';
    return (document['kind']?.toString() ?? 'invoice') == 'invoice' &&
        jobId.isNotEmpty && blockedJobs.contains(jobId);
  }

  Future<void> replaceFromServer(
    String businessId,
    List<Map<String, dynamic>> documents, {
    String? kind,
  }) async {
    await _ensureRecoveryAliasTable();
    await _database.transaction(() async {
      final fences = await _retirementFences(businessId);
      // A pending request can be rejected later. Retain its exact prior row
      // rather than letting an unrelated full refresh erase the recovery data.
      final known = <String, Object?>{};
      if (kind == null || kind == 'estimate') {
        final estimates = await _database.customSelect(
          "SELECT id,document_number FROM local_documents WHERE business_id=? AND kind='estimate' AND document_number IS NOT NULL",
          variables: [Variable(businessId)],
        ).get();
        for (final row in estimates) {
          known[row.read<String>('id')] = row.data['document_number'];
        }
      }
      final visible = _visibleDocumentSql('local_documents');
      await _database.customStatement(
        kind == null
            ? "DELETE FROM local_documents WHERE business_id = ? AND sync_state = 'synced' AND kind<>'estimate' AND NOT EXISTS (SELECT 1 FROM local_document_identity_aliases a WHERE a.business_id=local_documents.business_id AND a.canonical_id=local_documents.id) AND $visible"
            : "DELETE FROM local_documents WHERE business_id = ? AND kind = ? AND sync_state = 'synced' AND kind<>'estimate' AND NOT EXISTS (SELECT 1 FROM local_document_identity_aliases a WHERE a.business_id=local_documents.business_id AND a.canonical_id=local_documents.id) AND $visible",
        kind == null ? [businessId] : [businessId, kind],
      );
      for (final incoming in documents) {
        final id = incoming['id']?.toString() ?? '';
        final number = incoming['kind'] == 'estimate' && id.isNotEmpty
            ? LocalEstimateNumber.existing(known[id]) : null;
        final document = number == null ? incoming : {...incoming, 'document_number': number};
        if (id.isEmpty || _serverDocumentBlocked(document,
          blockedDocuments: fences.documents, blockedJobs: fences.jobs)) {
          continue;
        }
        await _database.customStatement(
          '''
          INSERT INTO local_documents (
            id, business_id, job_id, customer_id, kind, document_number,
            status, display_status_code, closed_at, converted, total, document_date, future_date_flag, created_at, server_updated_at, row_version, sync_state
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'synced')
          ON CONFLICT(id) DO UPDATE SET
            job_id=excluded.job_id,
            customer_id=excluded.customer_id,
            kind=excluded.kind,
            document_number=excluded.document_number,
            status=excluded.status,
            display_status_code=excluded.display_status_code,
            closed_at=excluded.closed_at,
            converted=excluded.converted,
            total=excluded.total,
            document_date=excluded.document_date,
            future_date_flag=excluded.future_date_flag,
            created_at=excluded.created_at,
            server_updated_at=excluded.server_updated_at,
            row_version=excluded.row_version,
            sync_state='synced'
          WHERE local_documents.sync_state = 'synced'
          ''',
          [
            id,
            businessId,
            _text(document['job_id']),
            _text(document['customer_id']),
            document['kind']?.toString() ?? 'invoice',
            _text(document['document_number']),
            _text(document['status']),
            _text(document['display_status_code']),
            _unix(_date(document['closed_at'])),
            document['converted'] == true ? 1 : 0,
            _double(document['total_amount'] ?? document['total']) ?? 0,
            _documentDate(document['document_date']),
            document['future_date_flag'] == true ? 1 : 0,
            _unix(_date(document['created_at'])),
            _unix(_date(document['updated_at'])),
            _int(document['row_version']),
          ],
        );
      }
      for (final document in documents) {
        final id = document['id']?.toString() ?? '';
        if (document['kind'] == 'estimate' && id.isNotEmpty) {
          await LocalEstimateNumber.repair(_database, businessId, id,
            cachedIssued: document['issued_at'] != null || document['sent_at'] != null);
        }
      }
    });
  }

  /// Record a closure already acknowledged by briskers_close_invoice.
  /// This updates only the cached presentation index, not payments, totals,
  /// closure timestamps or pending offline invoice edits. Never call after
  /// Job completion alone or a failed/unconfirmed close request.
  Future<void> recordServerConfirmedClosed(
    String businessId,
    String invoiceId,
  ) async {
    await _database.customStatement(
      """UPDATE local_documents
         SET status = 'closed', display_status_code = 'closed'
         WHERE business_id = ? AND id = ? AND kind = 'invoice'
           AND sync_state = 'synced'""",
      [businessId, invoiceId],
    );
  }

  Future<Set<String>> deletedEstimateIds(String businessId) async {
    await LocalDocumentSqlStore.ensure(_database);
    final prefix = LocalDocumentDetailCache.key(businessId, '');
    final rows = await _database.customSelect(
      'SELECT cache_key FROM local_document_detail_deleted '
      'WHERE substr(cache_key, 1, ?) = ?',
      variables: [Variable(prefix.length), Variable(prefix)],
    ).get();
    return {
      for (final row in rows)
        row.read<String>('cache_key').substring(prefix.length),
    };
  }

  /// Called in the same transaction as releasing the number.
  Future<void> recordEstimateDeleted(String businessId, String estimateId) async {
    final key = LocalDocumentDetailCache.key(businessId, estimateId);
    await LocalDocumentSqlStore.ensure(_database);
    await _database.customStatement(
      "DELETE FROM local_documents WHERE business_id=? AND id=? AND kind='estimate'",
      [businessId, estimateId],
    );
    await _database.customStatement(
      'INSERT OR IGNORE INTO local_document_detail_deleted VALUES (?)', [key],
    );
    await _database.customStatement(
      'DELETE FROM local_document_details WHERE cache_key=?', [key],
    );
    await LocalEstimateNumber.ensureRepairQueue(_database);
    await _database.customStatement(
      'DELETE FROM local_estimate_number_sync_v2 WHERE business_id=? AND estimate_id=?',
      [businessId, estimateId],
    );
  }

  Future<void> _ensureInvoiceHistoryTable() => _database.customStatement(
    'CREATE TABLE IF NOT EXISTS local_invoice_history '
    '(business_id TEXT PRIMARY KEY NOT NULL, checked_at TEXT NOT NULL)',
  );

  Future<DateTime?> invoiceHistoryCheckedAt(String businessId) async {
    await _ensureInvoiceHistoryTable();
    final row = await _database.customSelect(
      'SELECT checked_at FROM local_invoice_history WHERE business_id=?',
      variables: [Variable(businessId)],
    ).getSingleOrNull();
    return DateTime.tryParse(row?.read<String>('checked_at') ?? '')?.toLocal();
  }

  Future<void> importInvoiceHistory(
    String businessId, List<Map<String, dynamic>> invoices,
  ) => _database.transaction(() async {
    await upsertFromServer(businessId, invoices);
    await _ensureInvoiceHistoryTable();
    await _database.customStatement(
      'INSERT OR REPLACE INTO local_invoice_history VALUES (?, ?)',
      [businessId, DateTime.now().toUtc().toIso8601String()],
    );
  });

  Future<void> upsertFromServer(
    String businessId,
    List<Map<String, dynamic>> documents,
  ) async {
    await _database.transaction(() async {
      final fences = await _retirementFences(businessId);
      for (final incoming in documents) {
        final id = incoming['id']?.toString() ?? '';
        final number = incoming['kind'] == 'estimate' && id.isNotEmpty
            ? await LocalEstimateNumber.stored(_database, businessId, id) : null;
        final document = number == null ? incoming : {...incoming, 'document_number': number};
        if (id.isEmpty || _serverDocumentBlocked(document,
          blockedDocuments: fences.documents, blockedJobs: fences.jobs)) {
          continue;
        }
        await _database.customStatement(
          '''
          INSERT INTO local_documents (
            id, business_id, job_id, customer_id, kind, document_number,
            status, display_status_code, closed_at, converted, total, document_date, future_date_flag, created_at, server_updated_at, row_version, sync_state
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'synced')
          ON CONFLICT(id) DO UPDATE SET
            job_id=excluded.job_id,
            customer_id=excluded.customer_id,
            kind=excluded.kind,
            document_number=excluded.document_number,
            status=excluded.status,
            display_status_code=excluded.display_status_code,
            closed_at=excluded.closed_at,
            converted=excluded.converted,
            total=excluded.total,
            document_date=excluded.document_date,
            future_date_flag=excluded.future_date_flag,
            created_at=excluded.created_at,
            server_updated_at=excluded.server_updated_at,
            row_version=excluded.row_version,
            sync_state='synced'
          WHERE local_documents.sync_state = 'synced'
          ''',
          [
            id,
            businessId,
            _text(document['job_id']),
            _text(document['customer_id']),
            document['kind']?.toString() ?? 'invoice',
            _text(document['document_number']),
            _text(document['status']),
            _text(document['display_status_code']),
            _unix(_date(document['closed_at'])),
            document['converted'] == true ? 1 : 0,
            _double(document['total_amount'] ?? document['total']) ?? 0,
            _documentDate(document['document_date']),
            document['future_date_flag'] == true ? 1 : 0,
            _unix(_date(document['created_at'])),
            _unix(_date(document['updated_at'])),
            _int(document['row_version']),
          ],
        );
      }
      for (final document in documents) {
        final id = document['id']?.toString() ?? '';
        if (document['kind'] == 'estimate' && id.isNotEmpty) {
          await LocalEstimateNumber.repair(_database, businessId, id,
            cachedIssued: document['issued_at'] != null || document['sent_at'] != null);
        }
      }
    });
  }

  Future<List<Map<String, dynamic>>> listByKind(
    String businessId, {
    required String kind,
  }) => _listByKind(businessId, kind: kind);

  Future<List<Map<String, dynamic>>> estimatesForCustomer(
    String businessId,
    String customerId,
  ) => _listByKind(businessId, kind: 'estimate', customerId: customerId);

  Future<List<Map<String, dynamic>>> _listByKind(
    String businessId, {
    required String kind,
    String? customerId,
  }) async {
    await LocalJobRetirement.ensureSchema(_database);
    await _ensureRecoveryAliasTable();
    final rows = await _database
        .customSelect(
          '''
      SELECT d.*, j.job_number, j.title AS job_title,
             coalesce(j.customer_name,c.display_name,'Customer') AS customer_name,
             coalesce(j.vehicle_label,'') AS vehicle_label
      FROM local_documents d
      LEFT JOIN local_jobs j
        ON j.business_id = d.business_id AND j.id = d.job_id
      LEFT JOIN local_customers c ON c.business_id=d.business_id
        AND c.id=d.customer_id
      WHERE d.business_id = ? AND d.kind = ?
        ${customerId == null ? '' : 'AND coalesce(d.customer_id,j.customer_id) = ?'}
        AND ${_visibleDocumentSql('d')}
      ORDER BY d.document_date DESC NULLS LAST, d.created_at DESC, d.id
      ''',
          variables: [
            Variable<String>(businessId),
            Variable<String>(kind),
            if (customerId != null) Variable<String>(customerId),
          ],
        )
        .get();

    String displayStatus(QueryRow row) {
      if (row.read<String>('id').startsWith('local-invoice-') &&
          row.read<String>('sync_state') == 'pending' &&
          (row.readNullable<String>('document_number')?.trim().isEmpty ?? true)) {
        return 'Pending sync';
      }
      final raw =
          row.readNullable<String>('display_status_code') ??
          row.readNullable<String>('status') ??
          '';
      if (raw.isEmpty) return '';
      return raw
          .split('_')
          .where((part) => part.isNotEmpty)
          .map(
            (part) => part.length == 1
                ? part.toUpperCase()
                : part[0].toUpperCase() + part.substring(1).toLowerCase(),
          )
          .join(' ');
    }

    final result = rows
        .map(
          (row) => <String, dynamic>{
            'id': row.read<String>('id'),
            'job_id': row.readNullable<String>('job_id'),
            'customer_id': row.readNullable<String>('customer_id'),
            'kind': row.read<String>('kind'),
            'document_number': row.readNullable<String>('document_number'),
            'status': row.readNullable<String>('status'),
            'converted': row.read<int>('converted') == 1,
            'row_version': row.readNullable<int>('row_version'),
            'display_status': displayStatus(row),
            'display_status_code': row.readNullable<String>(
              'display_status_code',
            ),
            'total_amount': row.read<double>('total'),
            'paid_amount': 0,
            'pending_payment': 0,
            'document_date': row.readNullable<String>('document_date'),
            'future_date_flag': row.read<int>('future_date_flag') == 1,
            'created_at': _isoFromDb(row.data['created_at']),
            'updated_at': _isoFromDb(row.data['server_updated_at']),
            'job_number': row.readNullable<String>('job_number'),
            'job_title': row.readNullable<String>('job_title'),
            'customer_name': row.readNullable<String>('customer_name'),
            'vehicle': row.readNullable<String>('vehicle_label'),
            '_local_snapshot': true,
          },
        )
        .toList();
    if (kind == 'estimate') {
      await LocalEstimateConversion(_database).projectRows(businessId, result);
    }
    if (kind == 'estimate' &&
        (await LocalJobRetirement.blockedDocumentIds(
          _database,
          businessId,
        )).isNotEmpty) {
      final cache = LocalDocumentDetailCache(database: _database);
      for (final document in result) {
        if (document['converted'] != true) continue;
        final detail = await cache.load(businessId, document['id'].toString()) ??
            await cache.projectEstimate(businessId, document);
        final indexVersion = num.tryParse(document['row_version']?.toString() ?? '');
        final detailVersion = num.tryParse(detail['row_version']?.toString() ?? '');
        if (detail['_retired_conversion'] == true &&
            (indexVersion == null || detailVersion == null || detailVersion >= indexVersion)) {
          document['converted'] = false;
          document['converted_invoice_id'] = null;
          document['converted_invoice_number'] = null;
          document['converted_invoice_date'] = null;
          document['display_status'] = DocumentPresentation(document).statusLabel;
        }
      }
    }
    return LocalInvoiceClosureStore(_database).projectRows(businessId, result);
  }

  Future<String?> createdAtForDocument(
    String businessId,
    String documentId,
  ) async {
    await LocalJobRetirement.ensureSchema(_database);
    await _ensureRecoveryAliasTable();
    final rows = await _database
        .customSelect(
          '''
      SELECT created_at
      FROM local_documents d
      WHERE business_id = ? AND id = ? AND ${_visibleDocumentSql('d')}
      LIMIT 1
      ''',
          variables: [
            Variable<String>(businessId),
            Variable<String>(documentId),
          ],
        )
        .get();
    if (rows.isEmpty) return null;
    return _isoFromDb(rows.first.data['created_at']);
  }

  Future<List<Map<String, dynamic>>> listByJob(
    String businessId,
    String jobId,
  ) async {
    await LocalJobRetirement.ensureSchema(_database);
    await _ensureRecoveryAliasTable();
    final rows = await _database
        .customSelect(
          '''
      SELECT d.*, j.job_number, j.customer_name, j.vehicle_label
      FROM local_documents d
      LEFT JOIN local_jobs j
        ON j.business_id = d.business_id AND j.id = d.job_id
      WHERE d.business_id = ? AND d.job_id = ?
        AND ${_visibleDocumentSql('d')}
      ORDER BY d.document_date DESC NULLS LAST, d.created_at DESC, d.id
      ''',
          variables: [Variable<String>(businessId), Variable<String>(jobId)],
        )
        .get();

    String displayStatus(QueryRow row) {
      if (row.read<String>('id').startsWith('local-invoice-') &&
          row.read<String>('sync_state') == 'pending') {
        return 'Pending sync';
      }
      final raw =
          row.readNullable<String>('display_status_code') ??
          row.readNullable<String>('status') ??
          '';
      if (raw.isEmpty) return '';
      return raw
          .split('_')
          .where((part) => part.isNotEmpty)
          .map(
            (part) => part.length == 1
                ? part.toUpperCase()
                : part[0].toUpperCase() + part.substring(1).toLowerCase(),
          )
          .join(' ');
    }

    return rows
        .map(
          (row) => <String, dynamic>{
            'id': row.read<String>('id'),
            'job_id': row.readNullable<String>('job_id'),
            'customer_id': row.readNullable<String>('customer_id'),
            'kind': row.read<String>('kind'),
            'document_number': row.readNullable<String>('document_number'),
            'status': row.readNullable<String>('status'),
            'display_status': displayStatus(row),
            'display_status_code': row.readNullable<String>(
              'display_status_code',
            ),
            'total_amount': row.read<double>('total'),
            'paid_amount': 0,
            'pending_payment': 0,
            'document_date': row.readNullable<String>('document_date'),
            'future_date_flag': row.read<int>('future_date_flag') == 1,
            'created_at': _isoFromDb(row.data['created_at']),
            'updated_at': _isoFromDb(row.data['server_updated_at']),
            'job_number': row.readNullable<String>('job_number'),
            'customer_name': row.readNullable<String>('customer_name'),
            'vehicle': row.readNullable<String>('vehicle_label'),
            '_local_snapshot': true,
          },
        )
        .toList();
  }

  Future<int> openEstimateCount(String businessId) async {
    final estimates = await listByKind(businessId, kind: 'estimate');
    return estimates.where((document) {
      final status = document['status']?.toString().toLowerCase() ?? '';
      return document['converted'] != true &&
          !const {'accepted', 'declined', 'expired', 'void'}.contains(status);
    }).length;
  }

  Stream<int> watchOpenEstimateCount(String businessId) {
    // Conversion is a read-only projection of the retained exact detail link.
    // A retirement notification invalidates localDocuments even though its
    // historical converted column has deliberately not been overwritten.
    return _database
        .customSelect(
          "SELECT id FROM local_documents WHERE business_id = ? AND kind = 'estimate'",
          variables: [Variable<String>(businessId)],
          readsFrom: {_database.localDocuments},
        )
        .watch()
        .asyncMap((_) => openEstimateCount(businessId));
  }

  /// The Home snapshot can come from SQLite or a stale server response.
  /// Apply the same durable lifecycle decisions as invoice pages before it
  /// supplies either a badge count or attention rows. No accounting writes.
  Future<Map<String, dynamic>> projectPendingCloseAttention(
    String businessId, Map<String, dynamic> snapshot,
  ) async {
    final raw = snapshot['pending_close_invoices'];
    if (raw is! List || raw.isEmpty) return snapshot;
    final documents = <Map<String, dynamic>>[
      for (final item in raw.whereType<Map>())
        if (item['business_id'] == null || item['business_id'] == businessId)
          {...Map<String, dynamic>.from(item),
            'id': (item['id'] ?? item['invoice_id'])?.toString() ?? '', 'kind': 'invoice'},
    ];
    final projected = await _homeInvoiceLifecycle(businessId, documents);
    return withoutClosedAttentionInvoices(snapshot, {
      for (final document in projected)
        if (DocumentPresentation(document).isClosed || DocumentPresentation(document).isVoid)
          document['id'].toString(),
    });
  }

  Future<List<Map<String, dynamic>>> _homeInvoiceLifecycle(
    String businessId, List<Map<String, dynamic>> documents,
  ) async {
    final ids = documents.map((row) => row['id'].toString()).where((id) => id.isNotEmpty).toSet();
    if (ids.isEmpty) return documents;
    await LocalDocumentSqlStore.ensure(_database);
    final indexed = await _database.customSelect(
      "SELECT d.id,d.status,d.display_status_code,d.closed_at,d.row_version,c.payload_json "
      "FROM local_documents d LEFT JOIN local_document_details c ON "
      "c.cache_key='briskers_document_detail_' || d.business_id || '_' || d.id "
      "AND NOT EXISTS(SELECT 1 FROM local_document_detail_deleted x WHERE x.cache_key=c.cache_key) "
      "WHERE d.business_id=? AND d.kind='invoice' AND d.id IN (SELECT value FROM json_each(?))",
      variables: [Variable(businessId), Variable(jsonEncode(ids.toList()))],
    ).get();
    final byId = <String, Map<String, dynamic>>{};
    for (final row in indexed) {
      final id = row.read<String>('id');
      var hint = <String, dynamic>{'id': id, 'kind': 'invoice',
        'status': row.data['status'], 'display_status_code': row.data['display_status_code'],
        'closed_at': row.data['closed_at']};
      final raw = row.readNullable<String>('payload_json');
      if (raw != null) {
        try {
          final saved = jsonDecode(raw);
          final indexedVersion = num.tryParse(row.data['row_version']?.toString() ?? '');
          final savedVersion = saved is Map ? num.tryParse(saved['row_version']?.toString() ?? '') : null;
          final reopenedIndex = hint['status']?.toString().toLowerCase() == 'reopened' ||
              hint['display_status_code']?.toString().toLowerCase() == 'reopened';
          final reopeningIsCurrent = reopenedIndex && (indexedVersion == null ||
              savedVersion == null || indexedVersion >= savedVersion);
          if (saved is Map && saved['id'] == id && saved['kind'] == 'invoice' &&
              (saved['business_id'] == null || saved['business_id'] == businessId) &&
              !reopeningIsCurrent && DocumentPresentation(Map<String,dynamic>.from(saved)).isClosed) {
            hint = {...hint, 'status': 'closed', 'display_status_code': 'closed',
              'closed_at': saved['closed_at']};
          }
        } on FormatException {
          // Unreadable snapshots cannot supply a closure decision.
        }
      }
      byId[id] = hint;
    }
    return LocalInvoiceClosureStore(_database).projectRows(businessId, [
      for (final document in documents)
        if (byId.containsKey(document['id']) &&
            (DocumentPresentation({...byId[document['id']]!, 'kind': 'invoice'}).isClosed ||
             DocumentPresentation({...byId[document['id']]!, 'kind': 'invoice'}).isVoid))
          {...document, ...byId[document['id']]!}
        else document,
    ]);
  }

  /// Read-only offline Home attention from the already-synced invoice index.
  /// Does not interpret a missing snapshot as evidence that invoices are paid.
  Future<Map<String, dynamic>> pendingCloseAttention(
    String businessId, {
    int limit = 25,
  }) async {
    await LocalJobRetirement.ensureSchema(_database);
    await _ensureRecoveryAliasTable();
    final where =
        '''
      d.business_id = ? AND d.kind = 'invoice'
      AND ${_visibleDocumentSql('d')}
      AND lower(replace(coalesce(d.display_status_code, ''), ' ', '_'))
          IN ('pending_close', 'pendingclose')
    ''';
    final rows = await _database
        .customSelect(
          '''
      SELECT d.id, d.document_number, d.job_id, d.customer_id,
             d.status,d.display_status_code,d.closed_at,
             coalesce(c.display_name,j.customer_name,'Customer') AS customer_name,
             coalesce(j.job_number,'') AS job_number,
             coalesce(j.vehicle_label,'') AS vehicle
      FROM local_documents d
      LEFT JOIN local_jobs j ON j.business_id = d.business_id
        AND j.id = d.job_id
      LEFT JOIN local_customers c ON c.business_id = d.business_id
        AND c.id = d.customer_id
      WHERE $where
      ORDER BY d.document_date DESC, d.created_at DESC
      ''',
          variables: [Variable<String>(businessId)],
        )
        .get();
    final snapshot = await projectPendingCloseAttention(businessId, {
      'counts': {'pending_close_invoices': rows.length},
      'pending_close_invoices': [
        for (final row in rows)
          <String, dynamic>{
            'id': row.read<String>('id'),
            'kind': 'invoice',
            'status': row.readNullable<String>('status'),
            'display_status_code': row.readNullable<String>('display_status_code'),
            'closed_at': row.data['closed_at'],
            'document_number': row.readNullable<String>('document_number'),
            'job_id': row.readNullable<String>('job_id'),
            'job_number': row.read<String>('job_number'),
            'customer_name': row.read<String>('customer_name'),
            'vehicle': row.read<String>('vehicle'),
          },
      ],
    });
    return {
      'count': (snapshot['counts'] as Map)['pending_close_invoices'],
      'items': (snapshot['pending_close_invoices'] as List).take(limit < 0 ? 0 : limit).toList(),
    };
  }

  /// Covers local/server recorded receipts without posting or finalizing.
  Future<int> openInvoiceCount(String businessId) async {
    final docs = await listByKind(businessId, kind: 'invoice');
    final receipts = await InvoicePaymentFeed(database: _database).load(businessId);
    final paid = invoiceRecordedReceiptTotals(receipts);
    final candidates = docs.where((d) => invoiceNeedsPayment(d,
        receipts: paid[d['id']?.toString()] ?? 0)).toList();
    final projected = await _homeInvoiceLifecycle(businessId, candidates);
    return projected.where((d) => !DocumentPresentation(d).isClosed &&
        !DocumentPresentation(d).isVoid).length;
  }

  Stream<int> watchOpenInvoiceCount(String businessId) async* {
    await LocalJobRetirement.ensureSchema(_database);
    await _ensureRecoveryAliasTable();
    yield* _database.customSelect(
      '''SELECT (SELECT COUNT(*) FROM local_documents
                 WHERE business_id=? AND kind='invoice') AS docs,
                (SELECT COUNT(*) FROM sync_outbox
                 WHERE business_id=? AND entity_type='invoice_payment_received'
                   AND state IN ('pending','inflight')) AS receipts''',
      variables: [Variable<String>(businessId), Variable<String>(businessId)],
      readsFrom: {_database.localDocuments, _database.syncOutbox},
    ).watch().asyncMap((_) => openInvoiceCount(businessId));
  }

  Future<List<Map<String, dynamic>>> search(
    String businessId,
    String query, {
    int limit = 30,
  }) async {
    await LocalJobRetirement.ensureSchema(_database);
    await _ensureRecoveryAliasTable();
    final value = query.trim().toLowerCase();
    if (value.isEmpty) return const [];
    final numeric = RegExp(r'^[0-9]+$').hasMatch(value);
    final like = '%$value%';
    final rows = await _database
        .customSelect(
          '''
      SELECT d.*, j.job_number, j.customer_name, j.vehicle_label
      FROM local_documents d
      LEFT JOIN local_jobs j
        ON j.business_id = d.business_id AND j.id = d.job_id
      WHERE d.business_id = ?
        AND ${_visibleDocumentSql('d')}
        AND (
          (
            ? = 1 AND (
              lower(COALESCE(d.document_number, '')) = ?
              OR lower(COALESCE(d.document_number, '')) = ?
              OR lower(COALESCE(j.job_number, '')) = ?
            )
          )
          OR (
            ? = 0 AND (
              lower(COALESCE(d.document_number, '')) LIKE ?
              OR lower(COALESCE(j.job_number, '')) LIKE ?
              OR lower(COALESCE(j.customer_name, '')) LIKE ?
            )
          )
        )
      ORDER BY d.document_date DESC NULLS LAST, d.created_at DESC, d.id
      LIMIT ?
      ''',
          variables: [
            Variable<String>(businessId),
            Variable<int>(numeric ? 1 : 0),
            Variable<String>(value),
            Variable<String>('I-$value'),
            Variable<String>('MB-$value'),
            Variable<int>(numeric ? 0 : 1),
            Variable<String>(like),
            Variable<String>(like),
            Variable<String>(like),
            Variable<int>(limit),
          ],
        )
        .get();

    return rows
        .map(
          (row) => <String, dynamic>{
            'id': row.read<String>('id'),
            'job_id': row.readNullable<String>('job_id'),
            'customer_id': row.readNullable<String>('customer_id'),
            'kind': row.read<String>('kind'),
            'document_number': row.readNullable<String>('document_number'),
            'status': row.readNullable<String>('status'),
            'total': row.read<double>('total'),
            'job_number': row.readNullable<String>('job_number'),
            'customer_name': row.readNullable<String>('customer_name'),
            'vehicle': row.readNullable<String>('vehicle_label'),
            '_local_snapshot': true,
          },
        )
        .toList();
  }

  // Preserve YYYY-MM-DD without converting a calendar date across timezones.
  // Legacy created_at is the Briskers import timestamp, not the issue date.
  String? _documentDate(Object? value) {
    final raw = value?.toString().trim() ?? '';
    if (raw.length < 10) return null;
    final date = raw.substring(0, 10);
    if (!RegExp(r'^[0-9]{4}-[0-9]{2}-[0-9]{2}').hasMatch(date)) {
      return null;
    }
    return DateTime.tryParse(date) == null ? null : date;
  }

  String? _isoFromDb(Object? value) {
    if (value == null) return null;
    if (value is DateTime) return value.toUtc().toIso8601String();
    if (value is int) {
      return DateTime.fromMillisecondsSinceEpoch(
        value * 1000,
        isUtc: true,
      ).toIso8601String();
    }
    return DateTime.tryParse(value.toString())?.toUtc().toIso8601String();
  }

  String? _text(Object? value) {
    final text = value?.toString();
    return text == null || text.isEmpty || text == 'null' ? null : text;
  }

  int? _int(Object? value) => int.tryParse(value?.toString() ?? '');
  double? _double(Object? value) => double.tryParse(value?.toString() ?? '');
  DateTime? _date(Object? value) => DateTime.tryParse(value?.toString() ?? '');
  int? _unix(DateTime? value) =>
      value == null ? null : value.toUtc().millisecondsSinceEpoch ~/ 1000;
}
