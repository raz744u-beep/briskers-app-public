import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'backup_archive.dart';

/// Compares saved shop records by ID. Database pages are a storage detail and
/// can change even when the user-facing record count stays the same.
class BackupRecordChanges {
  static const _kinds = {
    'Customers': ('local_customers', null),
    'Vehicles': ('local_vehicles', null),
    'Jobs': ('local_jobs', null),
    'Estimates': ('local_documents', 'estimate'),
    'Invoices': ('local_documents', 'invoice'),
    'Appointments': ('local_appointments', null),
    'Findings': ('local_findings', null),
    'Inspections': ('local_pre_inspections', null),
    'Service tasks': ('regular_payroll_tasks', null),
    'Task assignments': ('regular_payroll_portions', null),
    'General tasks': ('regular_payroll_shop_tasks', null),
    'Employees': ('regular_payroll_employees', null),
    'Payroll payments': ('regular_payroll_payments', null),
  };

  static const _syncFields = {'sync_state', 'server_updated_at', 'row_version'};

  static Map<String, Map<String, int>> compare(
    String previousPath,
    String currentPath,
    String businessId,
  ) {
    final before = sqlite3.open(previousPath, mode: OpenMode.readOnly);
    try {
      final after = sqlite3.open(currentPath, mode: OpenMode.readOnly);
      try {
        final oldTables = BackupArchive.schema(before).keys.toSet();
        final newTables = BackupArchive.schema(after).keys.toSet();
        final result = <String, Map<String, int>>{};
        for (final entry in _kinds.entries) {
          final (table, kind) = entry.value;
          final oldRows = _rows(before, oldTables, table, kind, businessId);
          final newRows = _rows(after, newTables, table, kind, businessId);
          final counts = _counts(oldRows, newRows);
          if (counts.values.any((count) => count > 0)) {
            result[entry.key] = counts;
          }
        }
        final oldTransactions = _transactions(before, oldTables, businessId);
        final newTransactions = _transactions(after, newTables, businessId);
        for (final kind in {
          'Expenses': 'expense',
          'Income': 'income',
        }.entries) {
          final counts = _counts(
            _withDirection(oldTransactions, kind.value),
            _withDirection(newTransactions, kind.value),
          );
          if (counts.values.any((count) => count > 0)) {
            result[kind.key] = counts;
          }
        }
        return result;
      } finally {
        after.close();
      }
    } finally {
      before.close();
    }
  }

  static Map<String, int> _counts(
    Map<String, Map<String, Object?>> before,
    Map<String, Map<String, Object?>> after,
  ) {
    int added = 0, updated = 0;
    for (final entry in after.entries) {
      final earlier = before[entry.key];
      if (earlier == null) {
        added++;
      } else if (jsonEncode(_ordered(earlier)) !=
          jsonEncode(_ordered(entry.value))) {
        updated++;
      }
    }
    return {
      'added': added,
      'updated': updated,
      'removed': before.keys.where((id) => !after.containsKey(id)).length,
    };
  }

  static Object? _ordered(Object? value) {
    if (value is Map<String, Object?>) {
      final keys = value.keys.toList()..sort();
      return {for (final key in keys) key: _ordered(value[key])};
    }
    if (value is List) return value.map(_ordered).toList();
    return value;
  }

  static Map<String, Map<String, Object?>> _rows(
    Database db,
    Set<String> tables,
    String table,
    String? kind,
    String businessId,
  ) {
    if (!tables.contains(table)) return {};
    final name = BackupArchive.quote(table);
    final columns = db.select('PRAGMA table_info($name)');
    final key = columns
        .where((column) => (column['pk'] as int) > 0)
        .map((column) => column['name'] as String)
        .toList();
    if (key.isEmpty) return {};

    final documentDetails =
        kind != null && tables.contains('local_document_details')
        ? "LEFT JOIN local_document_details detail ON "
              "detail.cache_key = 'briskers_document_detail_' || row.business_id || '_' || row.id"
        : '';
    final hasPayrollChanges =
        table == 'regular_payroll_payments' &&
        tables.contains('regular_payroll_amount_edits_v1');
    final payrollEdit = hasPayrollChanges
        ? ', (SELECT new_net FROM regular_payroll_amount_edits_v1 edit '
              'WHERE edit.business_id=row.business_id AND edit.operation_id=row.operation_id '
              'ORDER BY revision DESC LIMIT 1) AS latest_net'
        : '';
    final payrollFilter =
        table == 'regular_payroll_payments' &&
            tables.contains('regular_payroll_reversals_v1')
        ? ' AND NOT EXISTS (SELECT 1 FROM regular_payroll_reversals_v1 reversal '
              'WHERE reversal.business_id=row.business_id AND reversal.operation_id=row.operation_id)'
        : '';
    final rows = db.select(
      'SELECT row.*${documentDetails.isEmpty ? '' : ', detail.payload_json AS saved_detail'}'
      '$payrollEdit FROM $name row $documentDetails WHERE row.business_id = ?'
      '${kind == null ? '' : ' AND row.kind = ?'}$payrollFilter',
      [businessId, ?kind],
    );
    return {
      for (final row in rows)
        jsonEncode(key.map((column) => row[column]).toList()): {
          for (final entry in row.entries)
            if (!_syncFields.contains(entry.key) && entry.value != null)
              entry.key: entry.key == 'saved_detail'
                  ? _decode(entry.value)
                  : entry.value,
        },
    };
  }

  static Object? _decode(Object? json) {
    if (json is! String) return json;
    try {
      return jsonDecode(json);
    } on FormatException {
      return json;
    }
  }

  static Map<String, Map<String, Object?>> _transactions(
    Database db,
    Set<String> tables,
    String businessId,
  ) {
    if (!tables.contains('local_financial_cache')) return {};
    final rows = db.select(
      "SELECT cache_key,payload_json FROM local_financial_cache WHERE business_id=? "
      "AND (cache_key='transactions_snapshot' OR cache_key GLOB 'transaction_detail_*')",
      [businessId],
    );
    final records = <String, Map<String, Object?>>{};
    final summaries = <Map<String, Object?>>[];
    for (final row in rows) {
      final body = _decode(row['payload_json']);
      if (row['cache_key'] == 'transactions_snapshot' && body is List) {
        summaries.addAll(body.whereType<Map<String, Object?>>());
      } else if (body is Map<String, Object?> && body['id'] != null) {
        records[body['id'].toString()] = body;
      }
    }
    for (final row in summaries) {
      final id = row['id']?.toString();
      if (id != null && id.isNotEmpty) {
        records[id] = {...?records[id], ...row};
      }
    }
    if (tables.contains('local_financial_deletions')) {
      for (final row in db.select(
        'SELECT transaction_id FROM local_financial_deletions WHERE business_id=?',
        [businessId],
      )) {
        records.remove(row['transaction_id']);
      }
    }
    records.removeWhere(
      (_, row) =>
          const {'void', 'voided', 'deleted'}.contains(row['status']) ||
          row['sync_state'] == 'reversed',
    );
    return {
      for (final entry in records.entries)
        entry.key: Map.of(entry.value)
          ..removeWhere((key, _) => _syncFields.contains(key)),
    };
  }

  static Map<String, Map<String, Object?>> _withDirection(
    Map<String, Map<String, Object?>> transactions,
    String direction,
  ) =>
      Map.of(transactions)
        ..removeWhere((_, row) => row['direction'] != direction);
}
