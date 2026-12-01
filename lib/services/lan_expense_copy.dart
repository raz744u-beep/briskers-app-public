import 'dart:convert';

import 'package:drift/drift.dart';

import '../local/briskers_local_database.dart';
import 'lan_record_inventory.dart';
import 'local_financial_cache.dart' as financial;

class LanExpenseCopy {
  LanExpenseCopy(this.db)
    : _cache = financial.LocalFinancialCache(database: db);

  final BriskersLocalDatabase db;
  final financial.LocalFinancialCache _cache;

  static bool _eligible(Map<String, dynamic> row, String business) {
    final id = row['id'];
    final amount = num.tryParse('${row['amount']}');
    return id is String &&
        id.isNotEmpty &&
        !id.startsWith('local-') &&
        financial.LocalFinancialCache.matchesTransaction(row, business, id) &&
        financial.LocalFinancialCache.isStandaloneExpense(row) &&
        !financial.LocalFinancialCache.requiresOwnerAccountEdit(row) &&
        row['employee_id'] == null &&
        row['status'] == 'posted' &&
        const {null, 'synced'}.contains(row['sync_state']) &&
        DateTime.tryParse('${row['transaction_date']}') != null &&
        amount != null &&
        amount.isFinite &&
        amount > 0 &&
        row['account_id'] is String &&
        row['category_id'] is String;
  }

  Future<Set<String>> _blocked(String business) async {
    final pending = await db
        .customSelect(
          "SELECT DISTINCT entity_id FROM sync_outbox WHERE business_id=? AND state<>'done'",
          variables: [Variable(business)],
        )
        .get();
    return {
      ...await _cache.locallyVoidedExpenseIds(business),
      ...await _cache.reversedPayrollExpenseIds(business),
      for (final row in pending) row.read<String>('entity_id'),
    };
  }

  Future<List<Map<String, dynamic>>> share(String business) async {
    final proof = await _cache.loadServerConfirmedTransactions(business);
    if (proof.isEmpty) return [];
    final blocked = await _blocked(business);
    final rows = await _cache.loadTransactions(business, direction: 'expense');
    final records = <Map<String, dynamic>>[];
    for (final row in rows) {
      if (!_eligible(row, business) ||
          blocked.contains(row['id']) ||
          proof[row['id']] !=
              financial.LocalFinancialCache.serverTransactionSignature(row)) {
        continue;
      }
      final detail = await _cache.loadTransactionDetail(
        business,
        row['id'] as String,
      );
      if (detail == null ||
          !_eligible({...row, ...detail}, business) ||
          financial.LocalFinancialCache.serverTransactionSignature({
                ...row,
                ...detail,
                'transaction_date':
                    detail['transaction_date'] ??
                    detail['date'] ??
                    row['transaction_date'],
              }) !=
              proof[row['id']]) {
        continue;
      }
      final attachments = detail['attachments'];
      if (attachments is List &&
          attachments.any(
            (item) =>
                item is! Map ||
                !const {null, 'synced'}.contains(item['upload_state']) ||
                item['key'] is! String ||
                (item['key'] as String).isEmpty,
          )) {
        continue;
      }
      records.add({
        ...row,
        ...detail,
        'transaction_date': row['transaction_date'],
        'business_id': business,
        'sync_state': 'synced',
        if (attachments is List)
          'attachments': [
            for (final item in attachments.cast<Map>())
              {
                for (final entry in item.entries)
                  if (entry.key != 'local_file_path') entry.key: entry.value,
              },
          ],
      });
    }
    return records;
  }

  Future<int> copyMissing(
    String business,
    Object? bundle,
    Set<String> approved,
  ) async {
    if (bundle is! List) throw const FormatException('Invalid expense copy.');
    if (bundle.isEmpty || approved.isEmpty) return 0;
    return db.transaction(() async {
      final blocked = await _blocked(business);
      final existing = await _cache.payrollRecoveryInventory(business);
      final existingIds = {for (final row in existing) row['id']};
      final options = await _cache.loadOptions(business);
      Set<Object?> optionIds(String key) => {
        for (final row in (options[key] as List? ?? const []).whereType<Map>())
          row['id'],
      };
      final accounts = optionIds('accounts');
      final categories = {
        for (final row
            in (options['categories'] as List? ?? const []).whereType<Map>())
          if (row['name']?.toString().trim().toLowerCase() != 'payroll')
            row['id'],
      };
      final counterparties = optionIds('counterparties');
      final baselineRows = await db
          .customSelect(
            "SELECT payload_json FROM local_financial_cache "
            "WHERE business_id=? AND cache_key GLOB 'financial_baseline_v1_*'",
            variables: [Variable(business)],
          )
          .get();
      final baselineDates = [
        for (final row in baselineRows)
          DateTime.tryParse(
            '${(jsonDecode(row.read<String>('payload_json')) as Map)['verifiedAt']}',
          ),
      ];
      final copied = <Map<String, dynamic>>[];
      final ids = <String>{};
      for (final raw in bundle) {
        if (raw is! Map<String, dynamic> ||
            !_eligible(raw, business) ||
            raw['business_id'] != business ||
            !ids.add(raw['id'] as String)) {
          throw const FormatException('Invalid or duplicate LAN expense.');
        }
        final id = raw['id'] as String;
        final changed = DateTime.tryParse(
          '${raw['updated_at'] ?? raw['created_at']}',
        );
        if (!approved.contains(
              LanRecordInventory.recordIdentity(business, 'expense', id),
            ) ||
            existingIds.contains(id) ||
            blocked.contains(id) ||
            !accounts.contains(raw['account_id']) ||
            !categories.contains(raw['category_id']) ||
            (raw['counterparty_id'] != null &&
                !counterparties.contains(raw['counterparty_id'])) ||
            baselineDates.any(
              (date) =>
                  date == null || changed == null || changed.isAfter(date),
            )) {
          continue;
        }
        final attachments = raw['attachments'];
        if (attachments is List &&
            attachments.any(
              (item) =>
                  item is! Map ||
                  item.containsKey('local_file_path') ||
                  !const {null, 'synced'}.contains(item['upload_state']),
            )) {
          throw const FormatException(
            'Invalid LAN expense receipt references.',
          );
        }
        await _cache.saveTransactionDetail(business, id, raw);
        copied.add(raw);
      }
      if (copied.isNotEmpty) {
        await _cache.mergeServerTransactions(business, copied);
      }
      return copied.length;
    });
  }
}
