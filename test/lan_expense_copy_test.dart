import 'dart:convert';

import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/services/lan_expense_copy.dart';
import 'package:briskers_app/services/lan_financial_inventory.dart';
import 'package:briskers_app/services/lan_record_inventory.dart';
import 'package:briskers_app/services/local_financial_cache.dart' as financial;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('copies a verified standalone expense once without posting money', () async {
    const shop = 'shop';
    final sender = BriskersLocalDatabase(NativeDatabase.memory());
    final receiver = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(sender.close);
    addTearDown(receiver.close);
    final source = financial.LocalFinancialCache(database: sender);
    final destination = financial.LocalFinancialCache(database: receiver);
    await destination.saveOptions(shop, {
      'accounts': [
        {'id': 'checking'},
      ],
      'categories': [
        {'id': 'parts'},
      ],
    });
    final expense = <String, dynamic>{
      'id': 'expense-1',
      'business_id': shop,
      'direction': 'expense',
      'status': 'posted',
      'amount': 42,
      'transaction_date': '2026-11-28',
      'updated_at': '2026-11-28T12:00:00Z',
      'category_id': 'parts',
      'account_id': 'checking',
      'attachments': [
        {
          'id': 'receipt',
          'bucket': 'receipts',
          'key': 'key',
          'local_file_path': '/source-only',
        },
      ],
    };
    await source.saveTransactions(shop, [expense]);
    await source.saveTransactionDetail(shop, 'expense-1', expense);
    expect(await LanExpenseCopy(sender).share(shop), isEmpty);
    await source.saveServerConfirmedTransactions(shop, [expense]);
    final offer = await LanExpenseCopy(sender).share(shop);
    expect(offer, hasLength(1));
    expect(
      (offer.single['attachments'] as List).single,
      isNot(contains('local_file_path')),
    );
    final selected = {
      LanRecordInventory.recordIdentity(shop, 'expense', 'expense-1'),
    };
    final copy = LanExpenseCopy(receiver);
    final baseline = jsonEncode({'verifiedAt': '2026-11-28T11:00:00Z'});
    await receiver.customStatement(
      "INSERT INTO local_financial_cache (business_id,cache_key,payload_json) "
      "VALUES ('shop','financial_baseline_v1_test',?)",
      [baseline],
    );
    expect(await copy.copyMissing(shop, offer, selected), 0);
    await receiver.customStatement(
      "DELETE FROM local_financial_cache WHERE cache_key='financial_baseline_v1_test'",
    );
    await receiver.customStatement(
      "INSERT INTO local_financial_cache (business_id,cache_key,payload_json) "
      "VALUES ('shop','invoice_receipts_v1','broken')",
    );
    final receipt = <String, dynamic>{
      'invoice_id': 'invoice',
      'receipt_id': 'receipt',
      'server_payment_id': 'payment',
      'transaction_id': 'income',
      'amount': 42,
      'receipt_state': 'posted',
    };
    final both = {
      ...selected,
      LanFinancialInventory.receiptIdentity(shop, receipt)!,
    };
    await expectLater(
      receiver.transaction(() async {
        expect(await copy.copyMissing(shop, offer, both), 1);
        await LanFinancialInventory(
          receiver,
        ).copyPostedReceipts(shop, [receipt], both);
      }),
      throwsFormatException,
    );
    expect(await destination.loadTransactions(shop), isEmpty);
    expect(await destination.loadTransactionDetail(shop, 'expense-1'), isNull);
    expect(await copy.copyMissing(shop, offer, selected), 1);
    expect(await copy.copyMissing(shop, offer, selected), 0);
    expect((await destination.loadTransactions(shop)).single['amount'], 42);
    expect(
      (await destination.loadTransactionDetail(shop, 'expense-1'))!['amount'],
      42,
    );
    expect(await destination.loadServerConfirmedTransactions(shop), isEmpty);
    expect(await receiver.select(receiver.syncOutbox).get(), isEmpty);
  });
}
