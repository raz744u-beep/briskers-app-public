import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/services/appointment_sync_service.dart';
import 'package:briskers_app/services/briskers_api.dart';
import 'package:briskers_app/core/connection_mode.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('no-shows queue offline and replay for saved and provisional appointments', () async {
    SharedPreferences.setMockInitialValues({});
    final mode = BriskersConnectionModeController.instance;
    await mode.setMode(BriskersConnectionMode.offline);
    addTearDown(() => mode.setMode(BriskersConnectionMode.auto));
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final api = _NoShowApi();
    final service = AppointmentSyncService(database: db, api: api);
    await db.customStatement("""
      INSERT INTO local_appointments(id,business_id,customer_id,starts_at,
        ends_at,status,title,can_check_in,row_version,sync_state)
      VALUES('saved','shop','customer',100,200,'confirmed','Existing',1,7,'synced'),
        ('local-appointment-test','shop','customer',100,200,'confirmed','New',1,NULL,'pending')
    """);
    await db.customStatement("""
      INSERT INTO sync_outbox (business_id,entity_type,entity_id,operation,
        payload_json,state,created_at)
      VALUES ('shop','appointment_create','local-appointment-test','create','{}','pending',1)
    """);
    final create = await db.customSelect('SELECT id FROM sync_outbox').getSingle();
    for (final id in ['saved', 'local-appointment-test']) {
      await service.queueNoShow('shop', id, canManage: true);
    }
    await service.flushNoShows('shop');
    expect(api.calls, isEmpty);
    expect((await db.customSelect('SELECT status,can_check_in FROM local_appointments').get())
      .map((row) => (row.read<String>('status'), row.read<int>('can_check_in'))),
      everyElement(('no_show', 0)));
    await service.acknowledgeCreatedAppointment('shop', 'local-appointment-test',
      'permanent', create.read<int>('id'));
    await mode.setMode(BriskersConnectionMode.auto);
    await service.flushNoShows('shop');
    expect(api.calls, [('saved', 7), ('permanent', 1)]);
    expect(await db.customSelect('SELECT id FROM sync_outbox').get(), isEmpty);
    expect((await db.customSelect('SELECT status,sync_state FROM local_appointments').get())
      .map((row) => (row.read<String>('status'), row.read<String>('sync_state'))),
      everyElement(('no_show', 'synced')));
  });
  test('secretary cancellation stages locally without deleting appointment', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    final service = AppointmentSyncService(database: db);
    try {
      await db.customStatement("""
        INSERT INTO local_appointments(id,business_id,customer_id,starts_at,
          ends_at,status,title,can_check_in,row_version,sync_state)
        VALUES('appointment-1','shop-1','customer-1',100,200,
          'confirmed','Existing',1,7,'synced')
      """);
      await service.queueCancel('shop-1','appointment-1',canManage:true);
      final record = await db.customSelect(
        "SELECT status,sync_state FROM local_appointments WHERE id='appointment-1'",
      ).getSingle();
      expect(record.read<String>('status'),'cancelled');
      expect(record.read<String>('sync_state'),'pending');
      final op = await db.customSelect(
        "SELECT entity_type,base_row_version FROM sync_outbox WHERE entity_id='appointment-1'",
      ).getSingle();
      expect(op.read<String>('entity_type'),'appointment_cancel');
      expect(op.read<int>('base_row_version'),7);
      await expectLater(
        service.queueCancel('shop-1','appointment-1',canManage:true),
        throwsStateError,
      );
    } finally {
      await db.close();
    }
  });

  test('staff without appointment management cannot cancel', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    final service = AppointmentSyncService(database:db);
    try {
      await expectLater(service.queueCancel('shop','missing',canManage:false),
        throwsStateError);
    } finally {
      await db.close();
    }
  });
}

class _NoShowApi extends BriskersApi {
  final calls = <(String, int)>[];

  @override
  Future<int> syncOfflineAppointmentNoShow(String businessId, String appointmentId,
      {required String operationId, required int baseVersion}) async {
    calls.add((appointmentId, baseVersion));
    return baseVersion + 1;
  }
}
