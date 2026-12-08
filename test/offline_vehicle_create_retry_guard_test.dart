import 'dart:convert';

import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/customers/new_vehicle_screen.dart';
import 'package:briskers_app/services/offline_customer_vehicle_admin_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('editing only the plate keeps imported fields and newer saved mileage', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'briskers_connection_mode': 'offline',
    });
    final mode = BriskersConnectionModeController.instance;
    await mode.initialize();
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    debugUseLocalDatabase(db);
    addTearDown(() async {
      debugUseLocalDatabase(null);
      await db.close();
      SharedPreferences.setMockInitialValues({});
      await mode.initialize();
    });
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const original = {
      'id': 'vehicle',
      'year': 2018,
      'make': 'LAND ROVER',
      'model': 'Velar',
      'vin': 'synthetic-vin',
      'license_plate': 'OLD123',
      'license_state': 'Louisiana',
      'mileage': 10000.0,
      'color': 'Silver',
      'key_password': 'synthetic-key',
    };
    await tester.runAsync(() => db.customStatement("""
      INSERT INTO local_vehicles
        (id, business_id, year, make, model, vin, license_plate,
         license_state, mileage, color, key_password)
      VALUES ('vehicle', 'shop', 2018, 'LAND ROVER', 'Velar',
        'synthetic-vin', 'OLD123', 'Louisiana', 11000, 'Silver', 'synthetic-key')
    """));
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.push<bool>(
              context,
              MaterialPageRoute(builder: (_) => const NewVehicleScreen(
                businessId: 'shop', customerId: 'customer', vehicle: original,
              )),
            ),
            child: const Text('Open vehicle'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open vehicle'));
    await tester.pumpAndSettle();
    expect(find.text('LAND ROVER'), findsOneWidget);
    expect(find.text('Louisiana'), findsOneWidget);
    expect(find.text('Velar'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'License plate'), 'NEW123');
    final save = find.text('Save changes');
    await tester.scrollUntilVisible(save, 220, scrollable: find.byType(Scrollable).first);
    await tester.tap(save);
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }

    final saved = (await db.customSelect(
      "SELECT * FROM local_vehicles WHERE id='vehicle'",
    ).getSingle()).data;
    final outbox = await db.customSelect(
      "SELECT payload_json FROM sync_outbox WHERE entity_type='vehicle_update'",
    ).getSingle();
    final payload = jsonDecode(outbox.read<String>('payload_json')) as Map;
    final expected = {...original, 'license_plate': 'NEW123', 'mileage': 11000.0};
    for (final entry in expected.entries) {
      expect(saved[entry.key], entry.value);
      if (entry.key != 'id') expect(payload[entry.key], entry.value);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('attempted offline vehicle create cannot change replay payload', () async {
    final db=BriskersLocalDatabase(NativeDatabase.memory());
    final service=OfflineCustomerVehicleAdminService(database:db);
    try {
      final id=await service.queueVehicle('shop-1','customer-1',
        make:'BMW',model:'X5');
      await service.queueVehicle('shop-1','customer-1',
        vehicleId:id,make:'BMW',model:'X6');
      final merged=await db.customSelect(
        "SELECT payload_json FROM sync_outbox WHERE entity_type='vehicle_create'",
      ).get();
      expect(merged.length,1);
      expect(merged.single.read<String>('payload_json'),contains('"model":"X6"'));
      await db.customStatement(
        "UPDATE sync_outbox SET attempt_count=1 WHERE entity_type='vehicle_create'",
      );
      await expectLater(
        service.queueVehicle('shop-1','customer-1',
          vehicleId:id,make:'BMW',model:'X3'),
        throwsStateError,
      );
      final data=await db.customSelect(
        "SELECT payload_json FROM sync_outbox WHERE entity_type='vehicle_create'",
      ).getSingle();
      expect(data.read<String>('payload_json'),contains('"model":"X6"'));
    } finally { await db.close(); }
  });
}
