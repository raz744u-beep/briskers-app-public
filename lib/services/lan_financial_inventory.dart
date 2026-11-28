import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:drift/drift.dart';

import '../local/briskers_local_database.dart';
import 'lan_record_inventory.dart';
import 'invoice_payment_feed.dart';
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
    final payments = await InvoicePaymentFeed(database: db).load(business);
    final paymentEntries = <String, LanInventoryEntry>{};
    for (final receipt in payments) {
      final entry = receiptEntry(
        business,
        receipt,
        pendingIds.contains(receipt['invoice_id']),
      );
      if (entry == null) continue;
      if (paymentEntries.containsKey(entry.identity)) {
        paymentEntries[entry.identity] = (
          kind: entry.kind,
          identity: entry.identity,
          fingerprint: entry.fingerprint,
          pending: true,
          hasDocumentDetail: entry.hasDocumentDetail,
          review: entry.review,
        );
      } else {
        paymentEntries[entry.identity] = entry;
      }
    }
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
      ...paymentEntries.values,
    ];
  });

  static LanInventoryEntry? receiptEntry(
    String business,
    Map<String, dynamic> receipt,
    bool queued,
  ) {
    final invoice = receipt['invoice_id'];
    final id = receipt['server_payment_id'] ?? receipt['receipt_id'];
    if (invoice is! String || invoice.isEmpty || id is! String || id.isEmpty) {
      return null;
    }
    return entryFor(business, jsonEncode([invoice, id]), {
      'direction': 'payment',
      'counterparty': receipt['customer_name'],
      'transaction_date': receipt['transaction_date'],
      'amount': receipt['amount'],
      'status': receipt['receipt_state'],
      'document_number': receipt['document_number'],
      'document_id': invoice,
      'invoice_payment_id': receipt['server_payment_id'],
      'receipt_transaction_id': receipt['transaction_id'],
      'payment_method': receipt['payment_method'],
    }, receipt['receipt_state'] != 'posted' || queued);
  }

  static bool _posted(Map<String, dynamic> row) {
    final amount = num.tryParse('${row['amount']}');
    return row['receipt_state'] == 'posted' &&
        amount != null &&
        amount.isFinite &&
        amount > 0 &&
        [
          'invoice_id',
          'receipt_id',
          'transaction_id',
          'server_payment_id',
        ].every(
          (key) =>
              row[key] is String &&
              (row[key] as String).isNotEmpty &&
              !(row[key] as String).startsWith('local-'),
        );
  }

  Future<List<Map<String, dynamic>>> sharePostedReceipts(
    String business,
  ) async {
    final cache = financial.LocalFinancialCache(database: db);
    return (await cache.loadInvoiceReceipts(business)).where(_posted).toList();
  }

  static String? receiptIdentity(String business, Map<String, dynamic> row) =>
      !_posted(row)
      ? null
      : LanRecordInventory.recordIdentity(
          business,
          'payment',
          jsonEncode([row['invoice_id'], row['server_payment_id']]),
        );

  static Set<String> _receiptAliases(Map<String, dynamic> row) => {
    for (final key in [
      'receipt_id',
      'server_payment_id',
      'transaction_id',
      'operation_id',
    ])
      if (row[key] case final String id when id.isNotEmpty) id,
  };

  Future<int> copyPostedReceipts(
    String business,
    List<Map<String, dynamic>> records,
    Set<String> approved,
  ) => db.transaction(() async {
    if (!records.any((row) => approved.contains(receiptIdentity(business, row)))) {
      return 0;
    }
    final cache = financial.LocalFinancialCache(database: db);
    if (!await cache.hasServerInvoiceReceipts(business)) return 0;
    final existing = await cache.loadInvoiceReceipts(business, strict: true);
    final projected = await InvoicePaymentFeed(database: db).load(business);
    final income = await cache.loadTransactions(business, direction: 'income');
    final confirmed = await cache.loadServerConfirmedTransactions(business);
    final queued = await db
        .customSelect(
          "SELECT entity_id FROM sync_outbox WHERE business_id=? AND state<>'done'",
          variables: [Variable(business)],
        )
        .get();
    final pending = {for (final row in queued) row.read<String>('entity_id')};
    final occupied = {
      for (final row in [...existing, ...projected]) ..._receiptAliases(row),
    };
    final copied = <Map<String, dynamic>>[];
    for (final row in records) {
      final identity = receiptIdentity(business, row);
      if (identity == null ||
          !approved.contains(identity) ||
          (row['business_id'] != null && row['business_id'] != business) ||
          pending.contains(row['invoice_id']) ||
          pending.contains(row['transaction_id'])) {
        continue;
      }
      final aliases = _receiptAliases(row);
      if (aliases.any(occupied.contains)) continue;
      final matching = income.where(
        (item) =>
            item['id'] == row['transaction_id'] &&
            item['document_id'] == row['invoice_id'] &&
            item['invoice_payment_id'] == row['server_payment_id'] &&
            num.tryParse('${item['amount']}') ==
                num.tryParse('${row['amount']}') &&
            item['transaction_date'] == row['transaction_date'] &&
            confirmed[item['id']] ==
                financial.LocalFinancialCache.serverTransactionSignature(item),
      );
      if (matching.length != 1) continue;
      copied.add(row);
      occupied.addAll(aliases);
    }
    if (copied.isNotEmpty) {
      await cache.saveInvoiceReceipts(business, [...existing, ...copied]);
    }
    return copied.length;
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
      'Amount': amount != null && amount.isFinite
          ? amount.toStringAsFixed(2)
          : null,
      'Account': row['account'],
      'Category': row['category'],
      'Status': row['status'],
      'Invoice': row['document_number'],
      if (kind == 'payment') 'Method': row['payment_method'],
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
                  if (kind == 'payment') 'receipt_transaction_id',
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
