import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/local/briskers_local_database.dart' show BriskersLocalDatabase;
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/settings/expense_settings_screen.dart';
import 'package:briskers_app/services/local_financial_cache.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Force Offline shows saved transaction options at phone width', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final database = BriskersLocalDatabase(NativeDatabase.memory());
    debugUseLocalDatabase(database);
    final mode = BriskersConnectionModeController.instance;
    SharedPreferences.setMockInitialValues({
      'briskers_connection_mode': 'offline',
    });
    await mode.initialize();
    addTearDown(() async {
      debugUseLocalDatabase(null);
      await database.close();
      await mode.setMode(BriskersConnectionMode.auto);
    });
    await tester.runAsync(
      () => LocalFinancialCache().saveOptions('shop', {
        'accounts': [
          {'id': 'account', 'name': 'Shop checking'},
        ],
        'categories': [
          {
            'id': 'category',
            'name': 'Shop supplies',
            'normal_direction': 'expense',
          },
        ],
        'quick_templates': [
          {'id': 'template', 'name': 'Weekly supplies'},
        ],
      }),
    );

    for (final (page, title) in [
      (const AccountsSettingsScreen(businessId: 'shop'), 'Shop checking'),
      (const CategoriesSettingsScreen(businessId: 'shop'), 'Shop supplies'),
      (
        const QuickTransactionsSettingsScreen(businessId: 'shop'),
        'Weekly supplies',
      ),
    ]) {
      await tester.runAsync(() async {
        await tester.pumpWidget(MaterialApp(home: page));
        await database.customSelect('SELECT 1').get();
      });
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(find.textContaining('Bad state:'), findsNothing);
    }
    expect(tester.takeException(), isNull);
  });
}
