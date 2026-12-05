import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/local/briskers_local_database.dart'
    show BriskersLocalDatabase;
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/expenses_screen.dart';
import 'package:briskers_app/services/expense_filter_preferences.dart';
import 'package:briskers_app/services/local_financial_cache.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('typing directly into Payee finds saved matches offline', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final mode = BriskersConnectionModeController.instance;
    await mode.setMode(BriskersConnectionMode.offline);
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    debugUseLocalDatabase(db);
    addTearDown(() async {
      debugUseLocalDatabase(null);
      await db.close();
      await mode.setMode(BriskersConnectionMode.auto);
    });
    await LocalFinancialCache(database: db).saveOptions('shop', {
      'counterparties': [
        {'id': 'radiator', 'name': '1-800-Radiator'},
        {'id': 'rock', 'name': 'Rock Auto'},
      ],
    });
    await tester.pumpWidget(
      const MaterialApp(
        home: ExpensesScreen(businessId: 'shop', roleCode: 'secretary'),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    final filterButton = find.byTooltip('Transaction filters');
    expect(filterButton.hitTestable(), findsOneWidget);
    await tester.tap(filterButton);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Transaction filters'), findsOneWidget);
    final field = find.byKey(const ValueKey('expense-payee-filter'));
    await tester.tap(field);
    tester.view.viewInsets = const FakeViewPadding(bottom: 230);
    await tester.pumpAndSettle();
    await tester.enterText(field, 'radIAT');
    await tester.pumpAndSettle();
    final result = find.text('1-800-Radiator');
    expect(result, findsOneWidget);
    expect(result.hitTestable(), findsOneWidget);
    expect(find.text('Rock Auto'), findsNothing);
    await tester.tap(result);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, '1-800-Radiator');
    await tester.tap(find.text('Apply'));
    for (var i = 0; i < 15; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(
      (await ExpenseFilterPreferences.load('shop', 'secretary')).counterpartyId,
      'radiator',
    );
    await tester.tap(filterButton);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, '1-800-Radiator');
    final clearPayee = find.descendant(
      of: field,
      matching: find.byTooltip('Clear'),
    );
    await tester.tap(clearPayee);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(
      (await ExpenseFilterPreferences.load('shop', 'secretary')).counterpartyId,
      isNull,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
