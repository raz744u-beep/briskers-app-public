import 'package:briskers_app/core/briskers_colors.dart';
import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/customers/customers_screen.dart';
import 'package:briskers_app/screens/settings/navigation_settings_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Owner can recolor a hidden destination and reset its color', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({
      'briskers_dock_order_v1_shop': ['-customers', 'home'],
    });
    const preferences = ShopNavigationPreferences('shop');
    await tester.pumpWidget(
      const MaterialApp(home: NavigationSettingsScreen(businessId: 'shop')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Change Customers color'));
    await tester.pumpAndSettle();
    expect(find.text('Customers color'), findsOneWidget);
    await tester.tap(find.text('Burgundy'));
    await tester.pumpAndSettle();
    expect(
      (await preferences.loadColors())[ShopNavigationSection.customers],
      ShopNavigationPreferences.palette['Burgundy'],
    );
    expect((await preferences.load()).first.visible, isFalse);
    expect(
      await const ShopNavigationPreferences('other').loadColors(),
      isEmpty,
    );
    await tester.tap(find.byTooltip('Change Customers color'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Default'));
    await tester.pumpAndSettle();
    expect(await preferences.loadColors(), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Customer page heading and New button use the selected accent', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    debugUseLocalDatabase(db);
    addTearDown(() async {
      debugUseLocalDatabase(null);
      await db.close();
      await BriskersConnectionModeController.instance.setMode(
        BriskersConnectionMode.auto,
      );
    });
    await BriskersConnectionModeController.instance.setMode(
      BriskersConnectionMode.offline,
    );
    await tester.runAsync(
      () => db.customStatement(
        "INSERT INTO local_customers (id, business_id, display_name) "
        "VALUES ('sample', 'shop', 'Sample Customer')",
      ),
    );
    final accent = ShopNavigationPreferences.palette['Burgundy'];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BriskersPageAccent(
            color: accent,
            child: const CustomersScreen(businessId: 'shop', roleCode: 'owner'),
          ),
        ),
      ),
    );
    expect(tester.widget<Text>(find.text('Customers')).style?.color, accent);
    expect(find.text('Name, phone, VIN, or plate'), findsOneWidget);
    expect(
      tester
          .widget<FloatingActionButton>(find.byType(FloatingActionButton))
          .backgroundColor,
      accent,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });
}
