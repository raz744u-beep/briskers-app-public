import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/services/appointment_sync_service.dart';
import 'package:briskers_app/services/briskers_api.dart';
import 'package:briskers_app/services/local_appointment_repository.dart';
import 'package:briskers_app/services/local_document_detail_cache.dart';
import 'package:briskers_app/services/local_job_repository.dart';

class _FakeAppointmentApi extends BriskersApi {
  _FakeAppointmentApi({
    this.conflict = false,
    this.revokeAll = false,
  });

  final bool conflict;
  final bool revokeAll;
  var pullCalls = 0;
  int expectedCheckInVersion = 3;
  final checkInOperationIds = <String>[];
  final linkedJobs = <({String appointment, String job, bool create})>[];

  @override
  Future<Map<String, dynamic>> syncLocalAppointmentJob(
    String businessId,
    String appointmentId, {
    required String jobId,
    required bool createJob,
    required int? expectedRowVersion,
  }) async {
    linkedJobs.add((appointment: appointmentId, job: jobId, create: createJob));
    final result = await syncCheckInAppointment(
      businessId, appointmentId,
      operationId: 'local-job',
      expectedRowVersion: expectedRowVersion,
    );
    if (result['status'] == 'conflict') return result;
    result['job_id'] = jobId;
    (result['appointment'] as Map)['job_id'] = jobId;
    return result;
  }

  @override
  Future<Map<String, dynamic>> syncPullAppointments(
    String businessId, {
    int? afterCursor,
    String? afterAppointmentId,
    int limit = 250,
  }) async {
    pullCalls++;

    if (revokeAll) {
      return {
        'mode': 'permission_revoked',
        'revoke_all': true,
        'next_cursor': 20,
        'has_more': false,
        'bundles': <dynamic>[],
        'revoked_appointment_ids': <dynamic>[],
      };
    }

    if (pullCalls == 1) {
      return {
        'mode': 'bootstrap',
        'revoke_all': false,
        'bootstrap_cursor': 10,
        'next_appointment_id': 'appt-1',
        'has_more': false,
        'revoked_appointment_ids': <dynamic>[],
        'bundles': [
          {
            'id': 'appt-1',
            'customer_id': 'customer-1',
            'vehicle_id': 'vehicle-1',
            'employee_id': 'employee-1',
            'job_id': null,
            'request_id': null,
            'starts_at': '2026-10-01T14:00:00Z',
            'ends_at': '2026-10-01T15:00:00Z',
            'status': 'confirmed',
            'title': 'Brake inspection',
            'description': 'Brake noise',
            'customer': 'Jane Customer',
            'customer_phone_norm': '5045551234',
            'vehicle_year': 2020,
            'vehicle_make': 'BMW',
            'vehicle_model': 'X5',
            'vehicle': '2020 BMW X5',
            'mechanic': 'Mike Mechanic',
            'updated_at': '2026-09-30T20:00:00Z',
            'row_version': 3,
            'can_check_in': true,
          },
        ],
      };
    }

    return {
      'mode': 'incremental',
      'revoke_all': false,
      'next_cursor': 11,
      'has_more': false,
      'bundles': <dynamic>[],
      'revoked_appointment_ids': <dynamic>[],
    };
  }

  @override
  Future<Map<String, dynamic>> syncCheckInAppointment(
    String businessId,
    String appointmentId, {
    required String operationId,
    required int? expectedRowVersion,
  }) async {
    checkInOperationIds.add(operationId);
    if (conflict) {
      return {
        'status': 'conflict',
        'reason': 'row_version_mismatch',
        'server': {
          'id': appointmentId,
          'customer_id': 'customer-1',
          'vehicle_id': 'vehicle-1',
          'employee_id': 'employee-1',
          'job_id': null,
          'request_id': null,
          'starts_at': '2026-10-01T14:00:00Z',
          'ends_at': '2026-10-01T15:00:00Z',
          'status': 'confirmed',
          'title': 'Brake inspection',
          'description': 'Brake noise',
          'customer': 'Jane Customer',
          'customer_phone_norm': '5045551234',
          'vehicle_year': 2020,
          'vehicle_make': 'BMW',
          'vehicle_model': 'X5',
          'vehicle': '2020 BMW X5',
          'mechanic': 'Mike Mechanic',
          'updated_at': '2026-09-30T20:30:00Z',
          'row_version': 4,
          'can_check_in': true,
        },
      };
    }

    expect(expectedRowVersion, expectedCheckInVersion);
    return {
      'status': 'applied',
      'job_id': 'job-1',
      'appointment': {
        'id': appointmentId,
        'customer_id': 'customer-1',
        'vehicle_id': 'vehicle-1',
        'employee_id': 'employee-1',
        'job_id': 'job-1',
        'request_id': null,
        'starts_at': '2026-10-01T14:00:00Z',
        'ends_at': '2026-10-01T15:00:00Z',
        'status': 'arrived',
        'title': 'Brake inspection',
        'description': 'Brake noise',
        'customer': 'Jane Customer',
        'vehicle_year': 2020,
        'vehicle_make': 'BMW',
        'vehicle_model': 'X5',
        'vehicle': '2020 BMW X5',
        'mechanic': 'Mike Mechanic',
        'updated_at': '2026-09-30T20:31:00Z',
        'row_version': 4,
        'can_check_in': true,
      },
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('check-in opens a local job and sync acknowledges the same identity', () async {
    final database = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final api = _FakeAppointmentApi();
    final sync = AppointmentSyncService(api: api, database: database);
    final appointments = LocalAppointmentRepository(database: database);
    await sync.pull('business-1');
    final jobId = await sync.queueLocalJobCheckIn('business-1', 'appt-1');
    expect(await sync.queueLocalJobCheckIn('business-1', 'appt-1'), jobId);
    final appointment = await appointments.appointment('business-1', 'appt-1');
    expect(appointment?['job_id'], jobId);
    expect(appointment?['status'], 'arrived');
    expect(appointment?['check_in_pending'], true);
    final job = await LocalJobRepository(database: database).jobDetail(
      'business-1', jobId,
    );
    expect(job?.job['title'], 'Brake inspection');
    expect(job?.job['customer_name'], 'Jane Customer');
    expect(api.linkedJobs, isEmpty);
    expect(await sync.flush('business-1'), {'appt-1': jobId});
    expect(api.linkedJobs.single, (appointment: 'appt-1', job: jobId, create: true));
    expect((await appointments.appointment('business-1', 'appt-1'))?['job_id'], jobId);
  });

  test('a 4908 check-in can link the finished job already saved on the phone', () async {
    final database = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final api = _FakeAppointmentApi();
    final sync = AppointmentSyncService(api: api, database: database);
    await sync.pull('business-1');
    await sync.queueCheckIn('business-1', 'appt-1');
    await database.customStatement(
      r"""UPDATE sync_outbox SET payload_json=json_remove(payload_json,'$.allow_server_job')
         WHERE entity_type='appointment_checkin'""",
    );
    expect(await sync.flush('business-1', requireLocalJob: true), isEmpty);
    expect(api.checkInOperationIds, isEmpty);
    await database.customStatement(
      """INSERT INTO local_jobs (id,business_id,access_scope,title,status,
         customer_id,vehicle_id,sync_state)
         VALUES ('existing','business-1','full','Finished work','completed',
                 'customer-1','vehicle-1','synced')""",
    );
    final jobId = await sync.queueLocalJobCheckIn(
      'business-1', 'appt-1', existingJobId: 'existing',
    );
    expect(jobId, 'existing');
    final repository = LocalAppointmentRepository(database: database);
    final saved = (await repository.appointments('business-1')).single;
    expect(saved['linked_job_status'], 'completed');
    expect(saved['check_in_pending'], isTrue);
    expect(saved['status'], 'arrived');
    expect(await sync.flush('business-1'), {'appt-1': 'existing'});
    expect(api.linkedJobs.single, (appointment: 'appt-1', job: 'existing', create: false));
    final row = await database.customSelect(
      'SELECT status FROM local_jobs WHERE business_id=?',
      variables: [const Variable('business-1')],
    ).getSingle();
    expect(row.read<String>('status'), 'completed');
  });

  test('choosing a saved estimate holds the check-in without creating a job', () async {
    final database = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final api = _FakeAppointmentApi();
    final sync = AppointmentSyncService(api: api, database: database);
    final repository = LocalAppointmentRepository(database: database);
    await sync.pull('business-1');
    for (final (id, vehicle) in [('estimate-1', 'vehicle-1'), ('estimate-2', 'vehicle-2')]) {
      await database.customStatement(
        """INSERT INTO local_documents (id,business_id,customer_id,kind,status)
           VALUES (?,'business-1','customer-1','estimate','draft')""",
        [id],
      );
      await LocalDocumentDetailCache(database: database).save(
        'business-1', id, {'id': id, 'kind': 'estimate', 'vehicle_id': vehicle},
      );
    }
    final appointment = (await repository.appointment('business-1', 'appt-1'))!;
    final estimates = await repository.matchingEstimates('business-1', appointment, []);
    expect(estimates.map((estimate) => estimate['id']), ['estimate-1']);
    await sync.queueCheckIn('business-1', 'appt-1', allowServerJob: false);
    final arrived = await repository.appointment('business-1', 'appt-1');
    expect(arrived?['check_in_pending'], true);
    expect(arrived?['job_id'], isNull);
    expect(await sync.flush('business-1'), isEmpty);
    expect(api.checkInOperationIds, isEmpty);

    const provisionalJob = 'local-conversion-job-1';
    final cache = LocalDocumentDetailCache(database: database);
    await database.customStatement(
      """INSERT INTO local_jobs (id,business_id,access_scope,title,status,
         customer_id,vehicle_id,sync_state)
         VALUES (?,'business-1','full','Converted work','open',
                 'customer-1','vehicle-1','pending')""",
      [provisionalJob],
    );
    await cache.save('business-1', 'invoice-1', {
      'id': 'invoice-1', 'kind': 'invoice', 'job_id': provisionalJob,
    });
    await cache.save('business-1', 'estimate-1', {
      'id': 'estimate-1', 'kind': 'estimate',
      'converted': true, 'converted_invoice_id': 'invoice-1',
    });
    final convertedJob = await repository.jobForConvertedEstimate(
      'business-1', 'estimate-1',
    );
    expect(convertedJob, provisionalJob);
    await sync.queueLocalJobCheckIn('business-1', 'appt-1', existingJobId: convertedJob);
    expect((await repository.appointment('business-1', 'appt-1'))?['job_id'], provisionalJob);
    expect(await sync.flush('business-1'), isEmpty);
    await LocalJobRepository(database: database).remapProvisionalJob(
      'business-1', provisionalJob, 'permanent-job',
    );
    expect(await sync.flush('business-1'), {'appt-1': 'permanent-job'});
    expect(api.linkedJobs.single, (appointment: 'appt-1', job: 'permanent-job', create: false));
  });

  test('appointment sync bootstraps local schedule', () async {
    final database = BriskersLocalDatabase(NativeDatabase.memory());
    final sync = AppointmentSyncService(
      api: _FakeAppointmentApi(),
      database: database,
    );

    await sync.pull('business-1');

    final appt = await database.customSelect(
      '''
      SELECT status, customer_name, customer_phone_norm,
             vehicle_make, row_version, can_check_in, sync_state
      FROM local_appointments
      WHERE business_id = ? AND id = ?
      ''',
      variables: [
        const Variable<String>('business-1'),
        const Variable<String>('appt-1'),
      ],
    ).getSingle();

    expect(appt.read<String>('status'), 'confirmed');
    expect(appt.read<String>('customer_name'), 'Jane Customer');
    expect(
      appt.read<String>('customer_phone_norm'),
      '5045551234',
    );
    expect(appt.read<String>('vehicle_make'), 'BMW');
    expect(appt.read<int>('row_version'), 3);
    expect(appt.read<int>('can_check_in'), 1);
    expect(appt.read<String>('sync_state'), 'synced');

    await database.close();
  });

  test('queued offline check-in reconciles to arrived appointment', () async {
    final database = BriskersLocalDatabase(NativeDatabase.memory());
    final api = _FakeAppointmentApi();
    final sync = AppointmentSyncService(
      api: api,
      database: database,
    );

    await sync.pull('business-1');
    await sync.queueCheckIn('business-1', 'appt-1');

    final pending = await database.customSelect(
      '''
      SELECT sync_state
      FROM local_appointments
      WHERE id = 'appt-1'
      ''',
    ).getSingle();
    expect(pending.read<String>('sync_state'), 'pending');

    final jobs = await sync.flush('business-1');
    expect(jobs['appt-1'], 'job-1');

    final applied = await database.customSelect(
      '''
      SELECT status, job_id, row_version, sync_state
      FROM local_appointments
      WHERE id = 'appt-1'
      ''',
    ).getSingle();

    expect(applied.read<String>('status'), 'arrived');
    expect(applied.read<String>('job_id'), 'job-1');
    expect(applied.read<int>('row_version'), 4);
    expect(applied.read<String>('sync_state'), 'synced');

    final outbox = await database.customSelect(
      '''
      SELECT COUNT(*) AS count
      FROM sync_outbox
      WHERE entity_type = 'appointment_checkin'
      ''',
    ).getSingle();
    expect(outbox.read<int>('count'), 0);

    await database.close();
  });

  test('check-in conflict preserves queued local intent', () async {
    final database = BriskersLocalDatabase(NativeDatabase.memory());
    final sync = AppointmentSyncService(
      api: _FakeAppointmentApi(conflict: true),
      database: database,
    );

    await sync.pull('business-1');
    await sync.queueCheckIn('business-1', 'appt-1');
    final jobs = await sync.flush('business-1');
    expect(jobs, isEmpty);

    final local = await database.customSelect(
      '''
      SELECT status, row_version, sync_state
      FROM local_appointments
      WHERE id = 'appt-1'
      ''',
    ).getSingle();
    expect(local.read<String>('status'), 'confirmed');
    expect(local.read<int>('row_version'), 3);
    expect(local.read<String>('sync_state'), 'conflict');

    final outbox = await database.customSelect(
      '''
      SELECT state, last_error
      FROM sync_outbox
      WHERE entity_type = 'appointment_checkin'
      ''',
    ).getSingle();
    expect(outbox.read<String>('state'), 'conflict');
    expect(outbox.read<String>('last_error'), contains('row_version_mismatch'));

    await database.close();
  });

  test('an offline appointment carries its check-in to its server ID', () async {
    final database = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final api = _FakeAppointmentApi()..expectedCheckInVersion = 1;
    final sync = AppointmentSyncService(api: api, database: database);
    final repository = LocalAppointmentRepository(database: database);
    await database.customStatement(
      "INSERT INTO local_appointments "
      "(id,business_id,customer_id,starts_at,ends_at,status,title,can_check_in,sync_state) "
      "VALUES ('local-appointment-booked','business-1','customer-1',1,2,'confirmed','Service',0,'pending')",
    );
    await database.customStatement(
      """INSERT INTO sync_outbox (business_id,entity_type,entity_id,operation,
         payload_json,state,attempt_count,created_at)
         VALUES ('business-1','appointment_create','local-appointment-booked',
         'create','{}','pending',0,1)""",
    );
    const id = 'local-appointment-booked';
    expect((await repository.appointment('business-1', id))?['check_in_pending'], false);
    final jobId = await sync.queueLocalJobCheckIn('business-1', id);
    expect(await sync.queueLocalJobCheckIn('business-1', id), jobId);
    expect((await repository.appointment('business-1', id))?['check_in_pending'], true);
    expect(await sync.flush('business-1'), isEmpty);
    expect(api.checkInOperationIds, isEmpty);
    final create = await database.customSelect(
      "SELECT id FROM sync_outbox WHERE entity_type='appointment_create'",
    ).getSingle();
    await sync.acknowledgeCreatedAppointment(
      'business-1', id, 'appt-1', create.read<int>('id'),
    );
    expect(await repository.appointment('business-1', id), isNull);
    expect((await repository.appointment('business-1', 'appt-1'))?['check_in_pending'], true);
    expect(await sync.flush('business-1'), {'appt-1': jobId});
    expect(api.checkInOperationIds, hasLength(1));
    final checkedIn = await repository.appointment('business-1', 'appt-1');
    expect(checkedIn?['status'], 'arrived');
    expect(checkedIn?['job_id'], jobId);
    expect(checkedIn?['check_in_pending'], false);
  });

  test('permission revoke-all removes appointment cache and queue', () async {
    final database = BriskersLocalDatabase(NativeDatabase.memory());

    await database.customStatement(
      '''
      INSERT INTO local_appointments (
        id, business_id, customer_id, starts_at, ends_at,
        status, title, can_check_in, row_version, sync_state
      ) VALUES (?, ?, ?, ?, ?, 'confirmed', ?, 1, 3, 'pending')
      ''',
      [
        'appt-1',
        'business-1',
        'customer-1',
        DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000,
        DateTime.now().toUtc().add(const Duration(hours: 1))
                .millisecondsSinceEpoch ~/
            1000,
        'Brake inspection',
      ],
    );
    await database.customStatement(
      '''
      INSERT INTO sync_outbox (
        business_id, entity_type, entity_id, operation,
        payload_json, base_row_version, state,
        attempt_count, created_at
      ) VALUES (?, 'appointment_checkin', ?, 'checkin', ?, 3, 'pending', 0, ?)
      ''',
      [
        'business-1',
        'appt-1',
        '{"operation_id":"checkin-test","appointment_id":"appt-1"}',
        DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000,
      ],
    );
    await database.customStatement(
      '''
      INSERT INTO local_sync_states (
        business_id, scope, last_server_cursor, bootstrapped
      ) VALUES (?, 'appointments', 10, 1)
      ''',
      ['business-1'],
    );

    final sync = AppointmentSyncService(
      api: _FakeAppointmentApi(revokeAll: true),
      database: database,
    );

    await sync.pull('business-1');

    final appts = await database.customSelect(
      'SELECT COUNT(*) AS count FROM local_appointments',
    ).getSingle();
    final outbox = await database.customSelect(
      '''
      SELECT COUNT(*) AS count
      FROM sync_outbox
      WHERE entity_type = 'appointment_checkin'
      ''',
    ).getSingle();

    expect(appts.read<int>('count'), 0);
    expect(outbox.read<int>('count'), 0);

    await database.close();
  });
}
