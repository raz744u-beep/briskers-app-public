import 'package:briskers_app/core/briskers_colors.dart';
import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/screens/settings/catalog_settings_screen.dart';
import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/settings/invoice_statuses_settings_screen.dart';
import 'package:briskers_app/screens/settings/item_categories_settings_screen.dart';
import 'package:briskers_app/screens/settings/tax_invoicing_settings_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('invoicing settings show saved values in Force Offline', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final database = BriskersLocalDatabase(NativeDatabase.memory());
    debugUseLocalDatabase(database);
    final mode = BriskersConnectionModeController.instance;
    SharedPreferences.setMockInitialValues({
      'briskers_connection_mode': 'offline',
      'briskers_invoice_status_styles_shop':
          '[{"code":"open","name":"Saved Open","icon_key":"receipt"}]',
      'briskers_item_categories_shop':
          '[{"id":"parts","name":"Parts","active":true}]',
      'briskers_tax_settings_shop': '{"sales_tax_rate":0.0945,"invoice_warranty_message":"Saved warranty"}',
    });
    await mode.initialize();
    addTearDown(() async {
      debugUseLocalDatabase(null);
      await database.close();
      await mode.setMode(BriskersConnectionMode.auto);
    });
    await tester.pumpWidget(
      const MaterialApp(
        home: InvoiceStatusesSettingsScreen(businessId: 'shop'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Saved Open'), findsOneWidget);

    await tester.pumpWidget(
      const MaterialApp(home: ItemCategoriesSettingsScreen(businessId: 'shop')),
    );
    await tester.runAsync(() async {
      await database.customSelect('SELECT 1').get();
    });
    await tester.pumpAndSettle();
    expect(find.text('Parts'), findsOneWidget);
    expect(find.text('Add Category'), findsNothing);

    await tester.pumpWidget(
      const MaterialApp(home: TaxInvoicingSettingsScreen(businessId: 'shop')),
    );
    await tester.pumpAndSettle();
    expect(find.text('9.45'), findsOneWidget);
    expect(find.text('Saved warranty'), findsOneWidget);
    final save = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Save invoicing settings'),
    );
    expect(save.onPressed, isNull);
    await tester.pumpWidget(
      const MaterialApp(home: CatalogSettingsScreen(businessId: 'shop')),
    );
    await tester.runAsync(() => database.customSelect('SELECT 1').get());
    await tester.pumpAndSettle();
    final add = find.byType(FloatingActionButton);
    expect(
      tester.widget<FloatingActionButton>(add).backgroundColor,
      BriskersColors.invoices,
    );
    expect(
      tester.widget<FilterChip>(find.byType(FilterChip)).checkmarkColor,
      BriskersColors.invoices,
    );
    await tester.tap(add);
    await tester.pumpAndSettle();
    final saveItem = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Save Item'),
    );
    expect(
      saveItem.style?.backgroundColor?.resolve({}),
      BriskersColors.invoices,
    );
    expect(tester.takeException(), isNull);
  });
}
