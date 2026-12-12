import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/local/briskers_local_database.dart' show BriskersLocalDatabase;
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/expenses_screen.dart';
import 'package:briskers_app/services/expense_filter_preferences.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Expense date choice survives screen destruction and cold preferences offline', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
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
    Future<void> drain() async {
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
    }
    const screen = MaterialApp(home: ExpensesScreen(businessId: 'shop', roleCode: 'secretary'));
    await tester.pumpWidget(screen);
    await drain();
    expect(find.byTooltip('Transaction tools'), findsNothing);
    expect(find.text('Review payroll expenses'), findsNothing);
    final search = tester.widget<SearchBar>(find.byType(SearchBar));
    expect(search.elevation, isNull);
    expect(search.shadowColor, isNull);
    await tester.tap(find.text('All Time'));
    await drain();
    await tester.tap(find.text('Last 30 days'));
    await drain();
    expect((await ExpenseFilterPreferences.load('shop', 'secretary')).dateRange, '30d');
    await tester.pumpWidget(const SizedBox.shrink());
    await drain();
    final prefs = await SharedPreferences.getInstance();
    final disk = {for (final key in prefs.getKeys()) key: prefs.get(key)!};
    SharedPreferences.setMockInitialValues(disk);
    await tester.pumpWidget(screen);
    await drain();
    expect(find.text('30 days'), findsOneWidget);
    expect(find.text('All Time'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await drain();
  });

  testWidgets('owner can reveal and hide transaction tools at phone width',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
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
    await tester.pumpWidget(const MaterialApp(
      home: ExpensesScreen(businessId: 'shop', roleCode: 'owner'),
    ));
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    final payroll = find.text('Review payroll expenses');
    final history = find.text('Download missing history to this device');
    expect(payroll, findsNothing);
    expect(history, findsNothing);
    final tools = find.byTooltip('Transaction tools');
    await tester.ensureVisible(tools);
    await tester.tap(tools);
    await tester.pump();
    expect(payroll, findsOneWidget);
    expect(history, findsOneWidget);
    await tester.tap(find.byTooltip('Hide transaction tools'));
    await tester.pump();
    expect(payroll, findsNothing);
    expect(history, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
