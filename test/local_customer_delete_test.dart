import 'dart:io';

import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/services/appointment_sync_service.dart';
import 'package:briskers_app/services/local_customer_delete.dart';
import 'package:briskers_app/services/local_document_detail_cache.dart';
import 'package:briskers_app/services/local_owner_authorization.dart';
import 'package:briskers_app/services/offline_customer_vehicle_admin_service.dart';
import 'package:briskers_app/services/offline_document_draft_service.dart';
import 'package:briskers_app/services/offline_job_admin_service.dart';
import 'package:briskers_app/services/sync_replay_fence.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _business = 'synthetic-shop';
const _request = 'synthetic-web-request';

class _Enrollment implements OwnerEnrollmentStore {
  @override
  Future<String?> read() async => null;
  @override
  Future<void> write(String value) async {}
  @override
  Future<void> clear() async {}
}

LocalOwnerAuthorization _authority() {
  const identity = OwnerSessionIdentity('synthetic-owner', 'synthetic-session');
  return LocalOwnerAuthorization(
    store: _Enrollment(),
    currentIdentity: () => identity,
    verifyOwner: (business) async => VerifiedOwnerEnrollment(identity, business),
    verifyLocalOwner: (business) async => VerifiedOwnerEnrollment(identity, business),
    authenticateDevice: () async => true,
  );
}

Future<String> _seed(BriskersLocalDatabase db) async {
  final admin = OfflineCustomerVehicleAdminService(database: db);
  final customer = await admin.queueCustomerCreate(_business, name: 'Synthetic customer');
  final vehicle = await admin.queueVehicle(_business, customer, make: 'Audi', model: 'Q5');
  final starts = DateTime.utc(2026, 12, 3, 15);
  await AppointmentSyncService(database: db).queueCreate(
    _business,
    customerId: customer,
    vehicleId: vehicle,
    title: 'Synthetic website appointment',
    startsAt: starts,
    endsAt: starts.add(const Duration(hours: 1)),
    websiteBookingOperationId: _request,
  );
  return customer;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('select all cancels an unsent website booking and survives restart', () async {
    final directory = await Directory.systemTemp.createTemp('briskers-customer-delete-');
    final file = File('${directory.path}/test.sqlite');
    var db = BriskersLocalDatabase(NativeDatabase(file));
    try {
      final customer = await _seed(db);
      final unrelated = await OfflineCustomerVehicleAdminService(database: db)
          .queueCustomerCreate(_business, name: 'Unrelated synthetic customer');
      final service = LocalCustomerDelete(db, await _authority().authorizeLocal(_business));
      final preview = await service.preview(_business, customer);
      expect(preview.counts, {
        LocalCustomerDeleteGroup.profile: 1,
        LocalCustomerDeleteGroup.vehicles: 1,
        LocalCustomerDeleteGroup.appointments: 1,
      });
      expect(await AppointmentSyncService(database: db).hasWebsiteBooking(_business, _request), isTrue);
      await expectLater(
        service.confirm(_business, preview, {LocalCustomerDeleteGroup.vehicles}),
        throwsStateError,
      );

      final staleQueue = await db.customSelect(
        "SELECT id FROM sync_outbox WHERE entity_type='appointment_create'",
      ).getSingle();
      await service.confirm(_business, preview, preview.counts.keys.toSet());
      await db.close();
      db = BriskersLocalDatabase(NativeDatabase(file));
      for (final table in ['local_vehicles', 'local_appointments', 'local_customer_vehicles']) {
        expect(await db.customSelect('SELECT * FROM $table').get(), isEmpty);
      }
      final customers = await db.customSelect('SELECT id FROM local_customers').getSingle();
      expect(customers.read<String>('id'), unrelated);
      final queue = await db.customSelect('SELECT entity_id FROM sync_outbox').getSingle();
      expect(queue.read<String>('entity_id'), unrelated);
      expect(await AppointmentSyncService(database: db).hasWebsiteBooking(_business, _request), isFalse);

      // Simulate a worker that already selected the outbox row before deletion.
      final fence = SyncReplayFence(db, networkAllowed: () => true);
      final queueId = staleQueue.read<int>('id');
      var transmitted = false;
      await expectLater(fence.run(
        _business, 'outbox:$queueId', () async => transmitted = true, outboxId: queueId,
      ), throwsA(isA<SyncReplayDeferred>()));
      expect(transmitted, isFalse);
    } finally {
      await db.close();
      await directory.delete(recursive: true);
    }
  });

  test('deleting an unsent website estimate releases its request marker', () async {
    SharedPreferences.setMockInitialValues({});
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    try {
      final customer = await _seed(db);
      final vehicle = await db.customSelect('SELECT id FROM local_vehicles').getSingle();
      final drafts = OfflineDocumentDraftService(database: db);
      final estimate = await drafts.createStandaloneEstimate(
        _business, customerId: customer, customerName: 'Synthetic customer',
        vehicleId: vehicle.read<String>('id'),
      );
      final appointments = AppointmentSyncService(database: db);
      await appointments.recordWebsiteEstimate(_business, 'synthetic-estimate-request', estimate);
      final service = LocalCustomerDelete(db, await _authority().authorizeLocal(_business));
      final preview = await service.preview(_business, customer);

      expect(preview.counts[LocalCustomerDeleteGroup.estimates], 1);
      expect(preview.selectionError({
        LocalCustomerDeleteGroup.vehicles,
        LocalCustomerDeleteGroup.appointments,
      }), isNotNull);
      await service.confirm(_business, preview, {LocalCustomerDeleteGroup.estimates});
      expect(await appointments.hasWebsiteBooking(_business, 'synthetic-estimate-request'), isFalse);
      expect(await appointments.hasWebsiteBooking(_business, _request), isTrue);
      expect(await LocalDocumentDetailCache(database: db).load(_business, estimate), isNull);
      expect(await db.customSelect('SELECT id FROM local_documents').get(), isEmpty);
      expect(await db.customSelect('SELECT id FROM local_customers').get(), hasLength(1));
    } finally {
      await db.close();
    }
  });

  test('a new local job is included and can be removed with its creation queue', () async {
    SharedPreferences.setMockInitialValues({});
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    try {
      final customer = await _seed(db);
      final vehicle = await db.customSelect('SELECT id FROM local_vehicles').getSingle();
      final jobId = await OfflineJobAdminService(database: db).queueJobCreate(
        _business, customerId: customer, customerName: 'Synthetic customer',
        vehicleId: vehicle.read<String>('id'), title: 'Synthetic job',
      );
      final service = LocalCustomerDelete(db, await _authority().authorizeLocal(_business));
      final preview = await service.preview(_business, customer);
      expect(preview.counts[LocalCustomerDeleteGroup.jobs], 1);
      expect(preview.selectionError({
        LocalCustomerDeleteGroup.vehicles,
        LocalCustomerDeleteGroup.appointments,
      }), isNotNull);
      await service.confirm(_business, preview, {LocalCustomerDeleteGroup.jobs});
      expect(await db.customSelect('SELECT id FROM local_jobs').get(), isEmpty);
      expect(await db.customSelect('SELECT job_id FROM local_job_work_dates').get(), isEmpty);
      expect(await db.customSelect("SELECT id FROM sync_outbox WHERE entity_type='job_create'").get(), isEmpty);
      expect(await db.customSelect('SELECT id FROM local_customers').get(), hasLength(1));
      expect(jobId, isNotEmpty);
    } finally {
      await db.close();
    }
  });

  test('a standalone vehicle finding prevents orphaning it', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    try {
      final customer = await _seed(db);
      final vehicle = await db.customSelect('SELECT id FROM local_vehicles').getSingle();
      final service = LocalCustomerDelete(db, await _authority().authorizeLocal(_business));
      final preview = await service.preview(_business, customer);
      await db.customStatement(
        "INSERT INTO local_findings(id,business_id,vehicle_id,body,status) VALUES(?,?,?,?,'open')",
        ['synthetic-finding', _business, vehicle.read<String>('id'), 'Synthetic finding'],
      );
      await expectLater(
        service.confirm(_business, preview, preview.counts.keys.toSet()),
        throwsStateError,
      );
      expect(await db.customSelect('SELECT id FROM local_findings').get(), hasLength(1));
      expect(await db.customSelect('SELECT id FROM local_vehicles').get(), hasLength(1));
      expect(await db.customSelect('SELECT id FROM sync_outbox').get(), hasLength(3));
    } finally {
      await db.close();
    }
  });

  test('changed preview and attempted upload preserve the entire local graph', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    try {
      final customer = await _seed(db);
      final service = LocalCustomerDelete(db, await _authority().authorizeLocal(_business));
      final preview = await service.preview(_business, customer);
      await db.customStatement(
        "UPDATE local_customers SET display_name='Edited synthetic name' WHERE id=?",
        [customer],
      );
      await expectLater(
        service.confirm(_business, preview, preview.counts.keys.toSet()),
        throwsStateError,
      );
      await db.customStatement(
        "UPDATE sync_outbox SET last_attempt_at=1 WHERE entity_id=?",
        [customer],
      );
      await expectLater(service.preview(_business, customer), throwsStateError);
      expect(await db.customSelect('SELECT id FROM local_customers').get(), hasLength(1));
      expect(await db.customSelect('SELECT id FROM local_appointments').get(), hasLength(1));
      expect(await db.customSelect('SELECT id FROM sync_outbox').get(), hasLength(3));
    } finally {
      await db.close();
    }
  });
}
