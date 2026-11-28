import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:drift/drift.dart';

import '../local/briskers_local_database.dart';
import 'lan_record_inventory.dart';
import 'local_financial_cache.dart' as financial;

/// A shop-scoped view of saved ledger records for comparison only.
class LanFinancialInventory {
  const LanFinancialInventory(this.db);

  final BriskersLocalDatabase db;

  Future<List<LanInventoryEntry>> read(
    String business,
  ) => db.transaction(() async {
    final cache = financial.LocalFinancialCache(database: db);
    final records = await cache.loadTransactions(
      business,
      includeCachedDetails: true,
    );
    final pendingRows = await db
        .customSelect(
          "SELECT DISTINCT entity_id FROM sync_outbox WHERE business_id=? AND state<>'done'",
          variables: [Variable(business)],
        )
        .get();
    final pendingIds = {
      for (final row in pendingRows) row.read<String>('entity_id'),
    };
    return [
      for (final row in records)
        if (row['id'] case final String id
            when id.isNotEmpty &&
                financial.LocalFinancialCache.matchesTransaction(
                  row,
                  business,
                  id,
                ) &&
                const {'expense', 'income'}.contains(row['direction']))
          entryFor(business, id, row, pendingIds.contains(id)),
    ];
  });

  static LanInventoryEntry entryFor(
    String business,
    String id,
    Map<String, dynamic> row,
    bool queued,
  ) {
    final kind = row['direction'] as String;
    final amount = num.tryParse('${row['amount']}');
    final fields = {
      'Name': row['counterparty'],
      'Date': row['transaction_date'],
      'Amount': amount != null && amount.isFinite ? amount.toStringAsFixed(2) : null,
      'Account': row['account'],
      'Category': row['category'],
      'Status': row['status'],
      'Invoice': row['document_number'],
    };
    final fingerprint = base64UrlEncode(
      const DartSha256()
          .hashSync(
            utf8.encode(
              jsonEncode([
                fields,
                for (final key in [
                  'account_id',
                  'category_id',
                  'counterparty_id',
                  'job_id',
                  'document_id',
                  'invoice_payment_id',
                  'payroll_operation_id',
                ])
                  row[key],
              ]),
            ),
          )
          .bytes,
    );
    return (
      kind: kind,
      identity: LanRecordInventory.recordIdentity(business, kind, id),
      fingerprint: fingerprint,
      pending:
          queued ||
          id.startsWith('local-') ||
          fields['Amount'] == null ||
          !const {null, 'synced'}.contains(row['sync_state']),
      hasDocumentDetail: false,
      review: {
        for (final field in fields.entries)
          if (field.value != null) field.key: _limited(field.value.toString()),
      },
    );
  }

  static String _limited(String value) =>
      value.length > 96 ? '${value.substring(0, 96)}…' : value;
}
