import 'dart:io';
import 'dart:async';
import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/local/briskers_local_database.dart' show BriskersLocalDatabase;
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/expenses_screen.dart';
import 'package:briskers_app/services/invoice_payment_feed.dart';
import 'package:briskers_app/services/local_financial_cache.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';


import 'package:flutter_test/flutter_test.dart';

class _BlockedReceipts extends InvoicePaymentFeed {
  _BlockedReceipts(BriskersLocalDatabase database) : super(database: database);

  final ready = Completer<List<Map<String, dynamic>>>();
  bool requested = false;

  @override
  Future<List<Map<String, dynamic>>> load(String businessId) {
    requested = true;
    return ready.future;
  }
}

void main() {
  testWidgets('cached expenses paint while receipt history is still reading', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final mode = BriskersConnectionModeController.instance;
    await mode.setMode(BriskersConnectionMode.offline);
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    final receipts = _BlockedReceipts(db);
    debugUseLocalDatabase(db);
    addTearDown(() async {
      if (!receipts.ready.isCompleted) receipts.ready.complete([]);
      await tester.pumpWidget(const SizedBox.shrink());
      debugUseLocalDatabase(null);
      await db.close();
      await mode.setMode(BriskersConnectionMode.auto);
    });
    await tester.runAsync(
      () => LocalFinancialCache(database: db).saveTransactions('shop', [
        {
          'id': 'recent-expense',
          'direction': 'expense',
          'counterparty': 'First page supplier',
          'amount': 21.25,
          'transaction_date': '2026-11-03',
        },
      ]),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ExpensesScreen(
          businessId: 'shop',
          roleCode: 'owner',
          invoiceFeed: receipts,
        ),
      ),
    );
    final supplier = find.text('First page supplier');
    for (var i = 0; i < 100 && !receipts.requested; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(receipts.requested, isTrue);
    expect(receipts.ready.isCompleted, isFalse);
    expect(supplier, findsOneWidget);
    expect(
      find.text('Opening saved transactions on this device'),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    receipts.ready.complete([]);
  });


  test('Expenses paints durable transaction rows before metadata/options',
      () {
    final source = File('lib/screens/expenses_screen.dart').readAsStringSync();
    final paint = source.indexOf('_transactions = localRows;');
    final options = source.indexOf(
      'final localOptions = await _localFinancial.loadOptions(',
    );
    expect(paint, greaterThan(0));
    expect(options, greaterThan(paint));
    expect(source, contains('WidgetsBinding.instance.addPostFrameCallback'));
    final firstPaintGuard = RegExp(
      r'if\s*\(_isCurrentLoad\(epoch, businessId\)\s*&&\s*'
      r'\(localRows\.isNotEmpty\s*\|\|\s*'
      r'BriskersConnectionModeController\.instance\.forceOffline\)\)',
    );
    expect(firstPaintGuard.hasMatch(source.substring(0, paint)), isTrue);
  });

  test('Expenses first paint retains existing ledger and receipt safeguards',
      () {
    final source = File('lib/screens/expenses_screen.dart').readAsStringSync();
    expect(source, contains('_invoiceReceipts ='));
    expect(source, contains('WarrantyReceiptReporting.unverified'));
    expect(source, contains('_showingLocal = true'));
    expect(source, contains('_transactionRefreshFailed'));
  });
}
