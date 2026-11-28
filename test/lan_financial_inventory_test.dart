import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/services/lan_financial_inventory.dart';
import 'package:briskers_app/services/lan_record_inventory.dart';
import 'package:briskers_app/services/local_financial_cache.dart' as financial;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'compares expense accounts and amounts without writing ledger changes',
    () async {
      final source = BriskersLocalDatabase(NativeDatabase.memory());
      final receiver = BriskersLocalDatabase(NativeDatabase.memory());
      addTearDown(source.close);
      addTearDown(receiver.close);

      Map<String, dynamic> expense(String id, int amount, String account) => {
        'id': id,
        'direction': 'expense',
        'transaction_date': '2026-11-28',
        'amount': amount,
        'account': account,
        'account_id': account,
        'counterparty': 'Parts supplier',
      };

      await financial.LocalFinancialCache(
        database: source,
      ).saveTransactions('shop', [
        expense('shared', 42, 'Checking'),
        expense('only-source', 21, 'Checking'),
        expense('local-queued', 55, 'Checking'),
      ]);
      final cache = financial.LocalFinancialCache(database: receiver);
      await cache.saveTransactions('shop', [expense('shared', 40, 'Cash')]);

      await cache.saveInvoiceReceipts('shop', [
        {
          'receipt_id': 'payment-1',
          'invoice_id': 'invoice-1',
          'amount': 10,
          'receipt_state': 'posted',
          'payment_method': 'Cash',
        },
      ]);
      final before = await cache.loadTransactions('shop');
      final sourceInventory = await LanFinancialInventory(source).read('shop');
      final receiverInventory = await LanFinancialInventory(
        receiver,
      ).read('shop');
      final result = LanRecordInventory.compare(
        sourceInventory,
        receiverInventory,
      );
      expect(result.onlyOnSource.single.review['Amount'], '21.00');
      expect(result.onlyOnDestination.single.kind, 'payment');
      expect(result.onlyOnDestination.single.review['Method'], 'Cash');
      final changed = result.different.single;
      expect(changed.review['Account'], 'Checking');
      expect(changed.review['Amount'], '42.00');
      expect(
        result.destinationVersions[changed.identity]!.review['Account'],
        'Cash',
      );
      expect(result.unverified.single.review['Amount'], '55.00');
      expect(await cache.loadTransactions('shop'), before);
      expect(await receiver.select(receiver.syncOutbox).get(), isEmpty);
      expect(
        await LanFinancialInventory(receiver).read('another-shop'),
        isEmpty,
      );
    },
  );
  test('copies a posted receipt only for matching confirmed income', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final cache = financial.LocalFinancialCache(database: db);
    final copy = LanFinancialInventory(db);
    final receipt = <String, dynamic>{
      'invoice_id': 'invoice',
      'receipt_id': 'receipt',
      'server_payment_id': 'payment',
      'transaction_id': 'income',
      'amount': 25,
      'receipt_state': 'posted',
      'transaction_date': '2026-11-28',
    };
    final preview = LanFinancialInventory.receiptEntry('shop', receipt, false)!;
    final changed = LanFinancialInventory.receiptEntry('shop', {
      ...receipt,
      'transaction_id': 'other-income',
    }, false)!;
    expect(changed.identity, preview.identity);
    expect(changed.fingerprint, isNot(preview.fingerprint));
    final selected = {LanFinancialInventory.receiptIdentity('shop', receipt)!};
    final income = <String, dynamic>{
      'id': 'income',
      'direction': 'income',
      'document_id': 'invoice',
      'invoice_payment_id': 'payment',
      'amount': 25,
      'transaction_date': '2026-11-28',
    };
    await cache.saveInvoiceReceipts('shop', []);
    await cache.saveTransactions('shop', [income]);
    expect(await copy.copyPostedReceipts('shop', [receipt], selected), 0);
    await cache.saveServerConfirmedTransactions('shop', [income]);
    await cache.saveInvoiceReceipts('shop', [
      {
        'receipt_id': 'payment',
        'invoice_id': 'invoice',
        'receipt_state': 'posted',
      },
    ]);
    expect(await copy.copyPostedReceipts('shop', [receipt], selected), 0);
    await cache.saveInvoiceReceipts('shop', []);
    expect(await copy.copyPostedReceipts('shop', [receipt], selected), 1);
    expect(await copy.copyPostedReceipts('shop', [receipt], selected), 0);
    expect(await cache.loadInvoiceReceipts('shop'), [receipt]);
    expect(await cache.loadTransactions('shop'), [income]);
    await db.customStatement(
      "UPDATE local_financial_cache SET payload_json='broken' "
      "WHERE business_id='shop' AND cache_key='invoice_receipts_v1'",
    );
    await expectLater(
      copy.copyPostedReceipts('shop', [receipt], selected),
      throwsFormatException,
    );
    final saved = await db
        .customSelect(
          "SELECT payload_json FROM local_financial_cache "
          "WHERE business_id='shop' AND cache_key='invoice_receipts_v1'",
        )
        .getSingle();
    expect(saved.read<String>('payload_json'), 'broken');
    expect(await db.select(db.syncOutbox).get(), isEmpty);
  });
}
