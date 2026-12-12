import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/local/briskers_local_database.dart'
    show BriskersLocalDatabase;
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/expenses/expense_entry_screen.dart';
import 'package:briskers_app/services/local_financial_cache.dart';
import 'package:briskers_app/services/receipt_card_fee.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('enabled payee fee adds rounded cents only to a base expense total', () {
    const payee = {'default_surcharge_percent': 3};
    num fee(
      Map<String, dynamic> receipt,
      Map<String, dynamic>? vendor, {
      bool expense = true,
    }) => ReceiptCardFee.percentFor(
      isExpense: expense,
      receipt: receipt,
      payee: vendor,
    );

    expect(ReceiptCardFee.total(19.99, fee({}, payee)), 20.59);
    expect(
      ReceiptCardFee.total(100, fee({}, {'default_surcharge_percent': 2.5})),
      102.50,
    );
    expect(fee({}, null), 0);
    expect(fee({}, {'default_surcharge_percent': 0}), 0);
    expect(fee({'credit_card_fee_included': true}, payee), 0);
    expect(
      fee({'review_confirmed': true, 'credit_card_fee_included': false}, payee),
      3,
    );
    expect(fee({'credit_card_fee_amount': 3}, payee), 0);
    expect(fee({}, payee, expense: false), 0);
  });

  test(
    'shop default starts at 3 percent and stays scoped to its business',
    () async {
      SharedPreferences.setMockInitialValues({});
      expect(await ReceiptCardFee.defaultFor('shop-a'), 3);
      await ReceiptCardFee.saveDefault('shop-a', 2.75);
      expect(await ReceiptCardFee.defaultFor('shop-a'), 2.75);
      expect(await ReceiptCardFee.defaultFor('shop-b'), 3);
    },
  );

  testWidgets(
    'vendor fee follows the payment account and saves the invoice expense total offline',
    (tester) async {
      final cache = await _prepareForm(tester);
      final navigationInset = FakeViewPadding(
        bottom: 48 * tester.view.devicePixelRatio,
      );
      tester.view.viewPadding = navigationInset;
      tester.view.padding = navigationInset;
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await _openForm(
        tester,
        const ExpenseEntryScreen(
          businessId: 'shop',
          documentId: 'invoice',
          contextLabel: 'Invoice #101',
        ),
      );
      await _waitFor(tester, find.text('Shop checking'));
      final save = find.widgetWithText(FilledButton, 'Save transaction');
      expect(tester.getBottomLeft(save).dy, closeTo(820 - 48 - 16, 0.5));
      await tester.enterText(
        find.widgetWithText(TextField, 'Amount'),
        '616.56',
      );
      FocusManager.instance.primaryFocus?.unfocus();
      final payee = find.byWidgetPredicate(
        (widget) =>
            widget is InputDecorator && widget.decoration.labelText == 'Payee',
      );
      await tester.ensureVisible(payee);
      await tester.tap(payee);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextFormField),
        'Mercedes Benz of New Orleans',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Use "Mercedes'), findsNothing);
      await tester.tap(find.text('Mercedes of New Orleans'));
      await tester.pumpAndSettle();
      final fee = find.text('Add 3% credit card fee');
      expect(fee, findsNothing);

      final account = find.byType(DropdownButtonFormField<String>);
      await tester.ensureVisible(account);
      await tester.tap(account);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Shop card').last);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        fee,
        -300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Fee \$18.50 • Total \$635.06'), findsOneWidget);
      await tester.tap(fee);
      await tester.pumpAndSettle();
      expect(find.text('Fee \$18.50 • Total \$635.06'), findsNothing);
      expect(find.widgetWithText(TextField, 'Amount'), findsOneWidget);
      await tester.tap(fee);
      await tester.pumpAndSettle();
      expect(find.text('Fee \$18.50 • Total \$635.06'), findsOneWidget);
      await tester.tap(save);
      await _waitFor(tester, find.text('Open expense'));
      final ledger = await tester.runAsync(
        () => cache.loadTransactions('shop'),
      );
      expect(ledger!.single['amount'], 635.06);
      expect(ledger.single['document_id'], 'invoice');
      expect(ledger.single['counterparty_id'], 'vendor');
    },
  );

  testWidgets(
    'expense category search filters cached options above the phone keyboard',
    (tester) async {
      await _prepareForm(tester);
      await _openForm(
        tester,
        const ExpenseEntryScreen(businessId: 'shop', documentId: 'invoice'),
      );
      final category = find.widgetWithText(InputDecorator, 'Category');
      await _waitFor(tester, find.text('Customer Parts'));
      await tester.ensureVisible(category);
      await tester.tap(category);
      await tester.pumpAndSettle();

      final search = find.widgetWithText(TextField, 'Search categories');
      expect(tester.widget<TextField>(search).autofocus, isTrue);
      tester.view.viewInsets = FakeViewPadding(
        bottom: 320 * tester.view.devicePixelRatio,
      );
      addTearDown(tester.view.resetViewInsets);
      await tester.enterText(search, 'unmatched');
      await tester.pumpAndSettle();
      expect(find.text('No matching categories'), findsOneWidget);

      await tester.enterText(search, '  INSUR  ');
      await tester.pumpAndSettle();
      final sheet = find.byType(BottomSheet);
      expect(
        find.descendant(of: sheet, matching: find.text('Customer Parts')),
        findsNothing,
      );
      final result = find.widgetWithText(ListTile, 'Car Insurance');
      expect(result.hitTestable(), findsOneWidget);
      expect(tester.getBottomRight(result).dy, lessThanOrEqualTo(500));
      await tester.tap(result);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.descendant(of: category, matching: find.text('Car Insurance')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'old expense keeps its saved amount unless the fee is explicitly enabled',
    (tester) async {
      final cache = await _prepareForm(tester);
      await tester.runAsync(
        () => cache.saveTransactionDetail('shop', 'prior-expense', {
          'id': 'prior-expense',
          'direction': 'expense',
          'amount': 616.56,
          'date': '2026-11-10',
          'category_id': 'parts',
          'account_id': 'card',
          'counterparty': 'Mercedes of New Orleans',
          'remarks': 'Original receipt notes',
        }),
      );
      await _openForm(
        tester,
        const ExpenseEntryScreen(
          businessId: 'shop',
          editTransactionId: 'prior-expense',
        ),
      );
      final feeSwitch = find.widgetWithText(
        SwitchListTile,
        'Add 3% credit card fee',
      );
      await _waitFor(tester, feeSwitch);
      expect(tester.widget<SwitchListTile>(feeSwitch).value, false);
      expect(find.widgetWithText(TextField, 'Amount'), findsOneWidget);
      await tester.tap(feeSwitch);
      await tester.pumpAndSettle();
      expect(find.text('Fee \$18.50 • Total \$635.06'), findsOneWidget);
      await tester.tap(find.text('Save transaction'));
      await _waitFor(tester, find.text('Open expense'));
      final edited = await tester.runAsync(
        () => cache.loadTransactionDetail('shop', 'prior-expense'),
      );
      expect(edited?['amount'], 635.06);
      expect(edited?['remarks'], 'Original receipt notes');
    },
  );
}

Future<LocalFinancialCache> _prepareForm(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final mode = BriskersConnectionModeController.instance;
  await mode.setMode(BriskersConnectionMode.offline);
  final db = BriskersLocalDatabase(NativeDatabase.memory());
  debugUseLocalDatabase(db);
  await tester.binding.setSurfaceSize(const Size(390, 820));
  addTearDown(() async {
    debugUseLocalDatabase(null);
    await db.close();
    await mode.setMode(BriskersConnectionMode.auto);
    await tester.binding.setSurfaceSize(null);
  });
  final cache = LocalFinancialCache(database: db);
  await tester.runAsync(
    () => cache.saveOptions('shop', {
      'accounts': [
        {
          'id': 'checking',
          'name': 'Shop checking',
          'kind': 'bank',
          'is_default_expense': true,
        },
        {'id': 'card', 'name': 'Shop card', 'kind': 'credit_card'},
      ],
      'categories': [
        {
          'id': 'parts',
          'name': 'Customer Parts',
          'normal_direction': 'expense',
        },
        {
          'id': 'insurance',
          'name': 'Car Insurance',
          'normal_direction': 'expense',
        },
      ],
      'counterparties': [
        {
          'id': 'vendor',
          'name': 'Mercedes of New Orleans',
          'default_surcharge_percent': 3,
        },
      ],
    }),
  );
  return cache;
}

Future<void> _openForm(WidgetTester tester, ExpenseEntryScreen screen) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push<void>(
              context,
              MaterialPageRoute(builder: (_) => screen),
            ),
            child: const Text('Open expense'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open expense'));
  await tester.pump();
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 100; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 30));
    if (finder.evaluate().isNotEmpty) return;
  }
  expect(finder, findsOneWidget);
}
