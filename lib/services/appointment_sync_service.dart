import 'sync_replay_fence.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';

import '../local/briskers_local_database.dart';
import '../core/connection_mode.dart';
import '../local/local_database_provider.dart';
import 'briskers_api.dart';
import 'local_job_quarantine.dart';
import 'local_job_retirement.dart';
import 'offline_job_admin_service.dart';

class AppointmentSyncService {
  AppointmentSyncService({
    BriskersApi api = const BriskersApi(),
    BriskersLocalDatabase? database,
  })  : _api = api,
        _database = database ?? localDatabase;

  static const _scope = 'appointments';
  static final StreamController<String> _syncEvents =
      StreamController<String>.broadcast();

  static Stream<String> get syncEvents => _syncEvents.stream;

  final BriskersApi _api;
  final BriskersLocalDatabase _database;
  final Random _random = Random.secure();

  Future<void> _ensureAppointmentDeletionIds() => _database.customStatement("""
    CREATE TABLE IF NOT EXISTS local_appointment_deletion_ids_v1 (
      business_id TEXT NOT NULL, appointment_id TEXT NOT NULL,
      PRIMARY KEY(business_id,appointment_id)
    )
  """);

  Future<void> pull(String businessId) async {
    final stateRows = await _database.customSelect(
      '''
      SELECT last_server_cursor, bootstrapped
      FROM local_sync_states
      WHERE business_id = ? AND scope = ?
      LIMIT 1
      ''',
      variables: [
        Variable<String>(businessId),
        const Variable<String>(_scope),
      ],
    ).get();

    int? cursor;
    var bootstrapped = false;
    if (stateRows.isNotEmpty) {
      cursor = stateRows.first.readNullable<int>('last_server_cursor');
      bootstrapped =
          stateRows.first.read<int>('bootstrapped') == 1;
    }

    if (!bootstrapped) {
      await _bootstrap(businessId);
      _syncEvents.add(businessId);
      return;
    }

    try {
      var pageCursor = cursor ?? 0;
      var hasMore = true;

      while (hasMore) {
        final response = await _api.syncPullAppointments(
          businessId,
          afterCursor: pageCursor,
        );

        if (response['revoke_all'] == true) {
          await _database.transaction(() async {
            await _clearCacheAndQueue(businessId);
            await _writeSyncState(
              businessId,
              cursor: null,
              bootstrapped: false,
              error: null,
            );
          });
          _syncEvents.add(businessId);
          return;
        }

        final bundles = List<dynamic>.from(
          response['bundles'] ?? const <dynamic>[],
        );
        final revoked = List<dynamic>.from(
          response['revoked_appointment_ids'] ??
              const <dynamic>[],
        ).map((value) => value.toString()).toList();

        final nextCursor =
            int.tryParse(response['next_cursor']?.toString() ?? '') ??
                pageCursor;
        hasMore = response['has_more'] == true;

        await _database.transaction(() async {
          for (final raw in bundles) {
            if (raw is! Map) continue;
            await _applyBundle(
              businessId,
              Map<String, dynamic>.from(raw),
            );
          }

          for (final appointmentId in revoked) {
            if (appointmentId.isEmpty) continue;
            await _removeAppointment(
              businessId,
              appointmentId,
            );
          }

          await _writeSyncState(
            businessId,
            cursor: nextCursor,
            bootstrapped: true,
            error: null,
          );
        });

        pageCursor = nextCursor;
      }
      _syncEvents.add(businessId);
    } catch (error) {
      await _writeSyncState(
        businessId,
        cursor: cursor,
        bootstrapped: bootstrapped,
        error: error.toString(),
      );
      rethrow;
    }
  }

  Future<void> _bootstrap(String businessId) async {
    String? afterAppointmentId;
    int? bootstrapCursor;
    var firstPage = true;
    var hasMore = true;

    try {
      while (hasMore) {
        final response = await _api.syncPullAppointments(
          businessId,
          afterAppointmentId: afterAppointmentId,
        );

        if (response['revoke_all'] == true) {
          await _database.transaction(() async {
            await _clearCacheAndQueue(businessId);
            await _writeSyncState(
              businessId,
              cursor: null,
              bootstrapped: false,
              error: null,
            );
          });
          return;
        }

        bootstrapCursor ??= int.tryParse(
          response['bootstrap_cursor']?.toString() ?? '',
        );

        final bundles = List<dynamic>.from(
          response['bundles'] ?? const <dynamic>[],
        );
        hasMore = response['has_more'] == true;
        final nextId =
            response['next_appointment_id']?.toString();

        await _database.transaction(() async {
          if (firstPage) {
            await _clearCacheOnly(businessId);
          }

          for (final raw in bundles) {
            if (raw is! Map) continue;
            await _applyBundle(
              businessId,
              Map<String, dynamic>.from(raw),
            );
          }
        });

        firstPage = false;
        afterAppointmentId =
            (nextId == null || nextId.isEmpty) ? null : nextId;

        if (hasMore && afterAppointmentId == null) {
          throw StateError(
            'Appointment bootstrap did not return a continuation ID.',
          );
        }
      }

      await _writeSyncState(
        businessId,
        cursor: bootstrapCursor ?? 0,
        bootstrapped: true,
        error: null,
      );
    } catch (error) {
      await _database.transaction(() async {
        await _clearCacheOnly(businessId);
        await _writeSyncState(
          businessId,
          cursor: null,
          bootstrapped: false,
          error: error.toString(),
        );
      });
      rethrow;
    }
  }

  /// A never-synchronized appointment starts as one local create operation.
  /// The server must allocate its permanent identity through an idempotent
  /// create endpoint before this queue is enabled for release.
  Future<String> queueCreate(
    String businessId, {
    required String customerId,
    String? vehicleId,
    required String title,
    String? description,
    required DateTime startsAt,
    required DateTime endsAt,
    String? employeeId,
    String? websiteBookingOperationId,
  }) async {
    if (customerId.isEmpty || title.trim().isEmpty ||
        !endsAt.isAfter(startsAt)) {
      throw ArgumentError('Valid customer, title, and appointment times required.');
    }
    await _checkCachedVehicleAssociation(businessId,customerId,vehicleId);
    final operationId =
        websiteBookingOperationId ?? _operationId('appointment-create');
    final localId = 'local-appointment-$operationId';
    final payload = <String, dynamic>{
      'operation_id': operationId,
      'local_id': localId,
      'customer_id': customerId,
      'vehicle_id': vehicleId,
      'title': title.trim(),
      'description': description,
      'starts_at': startsAt.toUtc().toIso8601String(),
      'ends_at': endsAt.toUtc().toIso8601String(),
      'employee_id': employeeId,
    };
    await _database.transaction(() async {
      if (websiteBookingOperationId != null) {
        if (await hasWebsiteBooking(businessId, websiteBookingOperationId)) {
          throw StateError('This website request was already booked on this device.');
        }
        await _database.customStatement(
          'INSERT INTO local_website_bookings (business_id, operation_id) VALUES (?, ?)',
          [businessId, websiteBookingOperationId],
        );
      }
      await _database.customStatement(
        """INSERT INTO local_appointments (
          id,business_id,customer_id,vehicle_id,employee_id,
          starts_at,ends_at,status,title,description,
          can_check_in,sync_state
        ) VALUES (?,?,?,?,?,?,?,?,?,?,0,'pending')""",
        [localId,businessId,customerId,vehicleId,employeeId,
         _unix(startsAt),_unix(endsAt),'confirmed',title.trim(),description],
      );
      await _database.customStatement(
        """INSERT INTO sync_outbox (
          business_id,entity_type,entity_id,operation,payload_json,
          base_row_version,state,attempt_count,created_at,last_attempt_at,last_error
        ) VALUES (?,'appointment_create',?,'create',?,NULL,'pending',0,?,NULL,NULL)""",
        [businessId,localId,jsonEncode(payload),_unix(DateTime.now().toUtc())],
      );
    });
    _syncEvents.add(businessId);
    return localId;
  }

  Future<void> _ensureWebsiteBookings() => _database.customStatement('''
    CREATE TABLE IF NOT EXISTS local_website_bookings (
      business_id TEXT NOT NULL,
      operation_id TEXT NOT NULL,
      PRIMARY KEY (business_id, operation_id)
    )
  ''');

  Future<void> _ensureWebsiteEstimateLinks() => _database.customStatement('''
    CREATE TABLE IF NOT EXISTS local_website_estimate_bookings (
      business_id TEXT NOT NULL,
      estimate_id TEXT NOT NULL,
      operation_id TEXT NOT NULL,
      PRIMARY KEY (business_id, estimate_id),
      UNIQUE (business_id, operation_id)
    )
  ''');

  Future<void> recordWebsiteEstimate(
    String businessId,
    String operationId,
    String estimateId,
  ) => _database.transaction(() async {
    await _ensureWebsiteBookings();
    await _ensureWebsiteEstimateLinks();
    await _database.customStatement(
      'INSERT INTO local_website_bookings (business_id, operation_id) VALUES (?, ?)',
      [businessId, operationId],
    );
    await _database.customStatement(
      'INSERT INTO local_website_estimate_bookings (business_id, estimate_id, operation_id) VALUES (?, ?, ?)',
      [businessId, estimateId, operationId],
    );
  });

  Future<void> releaseUnsentWebsiteEstimate(
    String businessId,
    String estimateId,
  ) => _database.transaction(() async {
    await _ensureWebsiteBookings();
    await _ensureWebsiteEstimateLinks();
    await _database.customStatement(
      'DELETE FROM local_website_bookings WHERE business_id=? AND operation_id IN '
      '(SELECT operation_id FROM local_website_estimate_bookings WHERE business_id=? AND estimate_id=?)',
      [businessId, businessId, estimateId],
    );
    await _database.customStatement(
      'DELETE FROM local_website_estimate_bookings WHERE business_id=? AND estimate_id=?',
      [businessId, estimateId],
    );
  });

  Future<bool> hasWebsiteBooking(String businessId, String operationId) async {
    await _ensureWebsiteBookings();
    final row = await _database.customSelect(
      'SELECT 1 FROM local_website_bookings WHERE business_id = ? AND operation_id = ?',
      variables: [Variable<String>(businessId), Variable<String>(operationId)],
    ).getSingleOrNull();
    return row != null;
  }

  Future<Set<String>> websiteBookings(String businessId) async {
    await _ensureWebsiteBookings();
    final rows = await _database.customSelect(
      'SELECT operation_id FROM local_website_bookings WHERE business_id = ?',
      variables: [Variable<String>(businessId)],
    ).get();
    return rows.map((row) => row.read<String>('operation_id')).toSet();
  }

  /// Cancel an appointment created offline before any upload attempt.
  /// Its original create operation is retained and modified to send status
  /// after creation, so the cancellation remains in appointment history.
  Future<void> cancelPendingCreate(
    String businessId, String appointmentId, {
    required bool canManage,
  }) async {
    if (!canManage) throw StateError('Appointment management access required.');
    if (!appointmentId.startsWith('local-appointment-')) {
      throw StateError('Expected a never-synced appointment.');
    }
    await _database.transaction(() async {
      final rows = await _database.customSelect(
        """SELECT job_id,status FROM local_appointments
           WHERE business_id=? AND id=?""",
        variables:[Variable<String>(businessId),Variable<String>(appointmentId)],
      ).get();
      if (rows.length!=1 || rows.single.readNullable<String>('job_id')!=null ||
          !{'confirmed','tentative'}.contains(rows.single.read<String>('status'))) {
        throw StateError('Appointment cannot be cancelled.');
      }
      final queued=await _database.customSelect(
        """SELECT id,payload_json,attempt_count,last_attempt_at
           FROM sync_outbox WHERE business_id=? AND entity_id=?
           AND entity_type='appointment_create' AND state='pending' LIMIT 1""",
        variables:[Variable<String>(businessId),Variable<String>(appointmentId)],
      ).get();
      if (queued.length!=1 || queued.single.read<int>('attempt_count')!=0 ||
          queued.single.readNullable<int>('last_attempt_at')!=null) {
        throw StateError('Creation has started syncing; reconcile first.');
      }
      final payload=Map<String,dynamic>.from(
        jsonDecode(queued.single.read<String>('payload_json')) as Map);
      payload['cancel_after_create']=true;
      await _database.customStatement(
        'UPDATE sync_outbox SET payload_json=? WHERE id=?',
        [jsonEncode(payload),queued.single.read<int>('id')],
      );
      await _database.customStatement(
        """UPDATE local_appointments SET status='cancelled',can_check_in=0
           WHERE business_id=? AND id=?""",
        [businessId,appointmentId],
      );
    });
    _syncEvents.add(businessId);
  }

  /// Stage a secretary/owner cancellation locally, without deleting history.
  /// Server replay is a separate release gate; never mark queued cancel synced
  /// until the version-guarded cancellation endpoint confirms it.
  Future<void> queueCancel(
    String businessId, String appointmentId, {
    required bool canManage,
  }) => _queueTerminalStatus(businessId, appointmentId,
      canManage: canManage, noShow: false);

  Future<void> queueNoShow(
    String businessId, String appointmentId, {
    required bool canManage,
  }) => _queueTerminalStatus(businessId, appointmentId,
      canManage: canManage, noShow: true);

  Future<void> _queueTerminalStatus(
    String businessId, String appointmentId, {
    required bool canManage,
    required bool noShow,
  }) async {
    if (!canManage) throw StateError('Appointment management access required.');
    final status = noShow ? 'no_show' : 'cancelled';
    final entityType = noShow ? 'appointment_no_show' : 'appointment_cancel';
    final operation = noShow ? 'no_show' : 'cancel';
    await _database.transaction(() async {
      final rows = await _database.customSelect(
        'SELECT * FROM local_appointments WHERE business_id=? AND id=?',
        variables:[Variable<String>(businessId),Variable<String>(appointmentId)],
      ).get();
      if (rows.length != 1) throw StateError('Appointment is not cached.');
      final row=rows.single;
      if (row.readNullable<String>('job_id') != null) {
        throw StateError('Manage this appointment from its linked job.');
      }
      if (!{'confirmed','tentative'}.contains(row.read<String>('status'))) {
        throw StateError('This appointment status cannot be changed.');
      }
      final syncState = row.read<String>('sync_state');
      if (noShow && syncState == 'pending' &&
          appointmentId.startsWith('local-appointment-')) {
        final checkIn = await _database.customSelect(
          """SELECT 1 FROM sync_outbox WHERE business_id=? AND entity_id=?
             AND entity_type='appointment_checkin' AND state='pending' LIMIT 1""",
          variables: [Variable(businessId), Variable(appointmentId)],
        ).getSingleOrNull();
        if (checkIn != null) throw StateError('The appointment is checked in.');
        final create = await _database.customSelect(
          "SELECT id FROM sync_outbox WHERE business_id=? AND entity_id=? "
          "AND entity_type='appointment_create' AND state IN ('pending','inflight')",
          variables: [Variable(businessId), Variable(appointmentId)],
        ).getSingleOrNull();
        if (create == null) throw StateError('The saved appointment creation is unavailable.');
        await _database.customStatement(
          "UPDATE local_appointments SET status='no_show',can_check_in=0 "
          'WHERE business_id=? AND id=?', [businessId,appointmentId],
        );
        return;
      }
      if (syncState != 'synced') {
        throw StateError('Resolve pending appointment changes first.');
      }
      final version = row.readNullable<int>('row_version');
      if (version == null) throw StateError('Refresh the saved appointment first.');
      await _enqueueTerminalStatus(businessId, appointmentId, version,
          status: status, entityType: entityType, operation: operation);
      await _database.customStatement(
        """UPDATE local_appointments SET status=?,sync_state='pending',
           can_check_in=0 WHERE business_id=? AND id=?""",
        [status,businessId,appointmentId],
      );
    });
    _syncEvents.add(businessId);
  }

  Future<void> _enqueueTerminalStatus(String businessId, String appointmentId,
      int version, {required String status, required String entityType,
      required String operation}) => _database.customStatement(
        """INSERT INTO sync_outbox
          (business_id,entity_type,entity_id,operation,payload_json,
           base_row_version,state,attempt_count,created_at)
          VALUES (?,?,?,?,?,?,'pending',0,?)""",
        [businessId,entityType,appointmentId,operation,jsonEncode({
          'operation_id':_operationId(entityType),
          'appointment_id':appointmentId,
          'status':status,
        }),version,
         _unix(DateTime.now().toUtc())],
      );

  /// Owner-only read of unresolved appointment deletion conflicts.
  /// Tombstoned records remain hidden from regular appointment lists.
  Future<List<Map<String, dynamic>>> deletionConflicts(
    String businessId, {required bool isOwner}) async {
    if (!isOwner) throw StateError('Owner access required.');
    final rows = await _database.customSelect(
      """SELECT o.id,o.entity_id,o.last_error,o.attempt_count,
                a.customer_name,a.title,a.status
         FROM sync_outbox o
         LEFT JOIN local_appointments a
           ON a.business_id=o.business_id AND a.id=o.entity_id
         WHERE o.business_id=? AND o.entity_type='appointment_delete'
           AND o.state='conflict'
         ORDER BY o.id""",
      variables:[Variable<String>(businessId)],
    ).get();
    return rows.map((row)=> <String,dynamic>{
      'queue_id':row.read<int>('id'),
      'appointment_id':row.read<String>('entity_id'),
      'customer':row.readNullable<String>('customer_name'),
      'title':row.readNullable<String>('title'),
      'status':row.readNullable<String>('status'),
      'attempts':row.read<int>('attempt_count'),
      'error':row.readNullable<String>('last_error'),
    }).toList();
  }

  // The one October test appointment has an orphaned local snapshot and
  // a repeatedly failing appointment_edit. This action is intentionally
  // restricted to the exact UUID and fails closed on all other records.
  static const orphanMockAppointmentId =
      '93356a11-f16a-4939-aaec-db5593273de3';

  /// Replace only this disposable mock's unsuccessful edit with an
  /// authenticated server-delete request, atomically. The local tombstone
  /// prevents sync pull from resurrecting the orphan before server ack.
  /// No customer, vehicle, job, document, payment or other queue is deleted.
  Future<void> queueDeleteVerifiedOrphanMock(
    String businessId, String appointmentId, {
    required bool isOwner,
  }) async {
    if (!isOwner || appointmentId != orphanMockAppointmentId) {
      throw StateError('Owner-only verified mock cleanup.');
    }
    await _database.transaction(() async {
      final cached = await _database.customSelect(
        'SELECT * FROM local_appointments WHERE business_id=? AND id=?',
        variables: [Variable<String>(businessId),
          Variable<String>(appointmentId)],
      ).get();
      if (cached.length != 1) {
        throw StateError('Mock appointment was not found. Nothing changed.');
      }
      final appointment = cached.single;
      if (appointment.read<String>('sync_state') != 'pending' ||
          appointment.read<String>('status') != 'arrived' ||
          appointment.readNullable<String>('request_id') != null) {
        throw StateError('Appointment state changed. Nothing deleted.');
      }
      final customerId = appointment.read<String>('customer_id');
      final vehicleId = appointment.readNullable<String>('vehicle_id');
      final jobId = appointment.readNullable<String>('job_id');
      if (customerId.isEmpty) {
        throw StateError('Cannot verify the mock customer identity.');
      }
      final customer = await _database.customSelect(
        'SELECT id FROM local_customers WHERE business_id=? AND id=? LIMIT 1',
        variables: [Variable<String>(businessId),
          Variable<String>(customerId)],
      ).get();
      if (customer.isNotEmpty) {
        throw StateError('Customer exists; orphan cleanup blocked.');
      }
      if (vehicleId != null && vehicleId.isNotEmpty) {
        final vehicle = await _database.customSelect(
          'SELECT id FROM local_vehicles WHERE business_id=? AND id=? LIMIT 1',
          variables: [Variable<String>(businessId),
            Variable<String>(vehicleId)],
        ).get();
        if (vehicle.isNotEmpty) {
          throw StateError('Vehicle exists; orphan cleanup blocked.');
        }
      }
      if (jobId != null && jobId.isNotEmpty) {
        final jobs = await _database.customSelect(
          'SELECT id FROM local_jobs WHERE business_id=? AND id=? LIMIT 1',
          variables: [Variable<String>(businessId), Variable<String>(jobId)],
        ).get();
        final docs = await _database.customSelect(
          'SELECT id FROM local_documents WHERE business_id=? AND job_id=? LIMIT 1',
          variables: [Variable<String>(businessId), Variable<String>(jobId)],
        ).get();
        if (jobs.isNotEmpty || docs.isNotEmpty) {
          throw StateError('Linked job or document exists. Cleanup blocked.');
        }
      }
      final queued = await _database.customSelect(
        'SELECT * FROM sync_outbox WHERE business_id=? AND entity_id=?',
        variables: [Variable<String>(businessId),
          Variable<String>(appointmentId)],
      ).get();
      if (queued.length != 1 ||
          queued.single.read<String>('entity_type') != 'appointment_edit' ||
          queued.single.read<String>('operation') != 'update' ||
          queued.single.read<String>('state') != 'pending' ||
          queued.single.read<int>('attempt_count') < 1) {
        throw StateError('Unexpected appointment operations; nothing removed.');
      }
      final version = appointment.readNullable<int>('row_version');
      if (version == null || version < 1) {
        throw StateError('Server revision missing. Cleanup needs review.');
      }
      // Always use a UUID: the server deletion RPC declares
      // p_operation_id uuid, unlike older prefixed operation keys.
      await _database.customStatement(
        'DELETE FROM sync_outbox WHERE business_id=? AND entity_id=? '
        "AND entity_type='appointment_edit' AND operation='update' "
        "AND state='pending' AND id=?",
        [businessId, appointmentId, queued.single.read<int>('id')],
      );
      await _database.customStatement(
        """INSERT INTO sync_outbox
          (business_id,entity_type,entity_id,operation,payload_json,
           base_row_version,state,attempt_count,created_at)
          VALUES (?,'appointment_delete',?,'delete',?,?,'pending',0,?)""",
        [businessId,appointmentId,jsonEncode({
          'operation_id': _uuidV4(),
          'appointment_id': appointmentId,
        }),version,_unix(DateTime.now().toUtc())],
      );
      await _database.customStatement(
        "UPDATE local_appointments SET sync_state='pending_delete',"
        ' can_check_in=0 WHERE business_id=? AND id=?',
        [businessId,appointmentId],
      );
    });
    _syncEvents.add(businessId);
  }

  String _uuidV4() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }

  /// The verified mock may have been deleted server-side long ago (or never
  /// existed). It must not leave a permanent deletion outbox entry merely
  /// because the ordinary revision-guarded delete RPC requires a server row.
  ///
  /// No local tombstone/queue is retired without a new authenticated,
  /// owner-authorized, server-side absence receipt. Fail closed if offline,
  /// unauthorized, wrong identity, changed local queue, or missing RPC.
  Future<bool> reconcileAbsentOrphanMock(
    String businessId, {
    required bool isOwner,
  }) async {
    if (!isOwner) {
      return false;
    }
    final local = await _database.customSelect(
      """SELECT id FROM local_appointments
         WHERE business_id=? AND id=? AND sync_state='pending_delete'
           AND status='arrived' AND request_id IS NULL LIMIT 1""",
      variables: [
        Variable<String>(businessId),
        const Variable<String>(orphanMockAppointmentId),
      ],
    ).get();
    if (local.length != 1) {
      return false;
    }

    final outbox = await _database.customSelect(
      'SELECT * FROM sync_outbox WHERE business_id=? AND entity_id=?',
      variables: [
        Variable<String>(businessId),
        const Variable<String>(orphanMockAppointmentId),
      ],
    ).get();
    if (outbox.length != 1 ||
        outbox.single.read<String>('entity_type') != 'appointment_delete' ||
        outbox.single.read<String>('operation') != 'delete' ||
        !const {'pending','conflict'}
            .contains(outbox.single.read<String>('state'))) {
      return false;
    }
    final candidate = outbox.single;
    final queueId = candidate.read<int>('id');
    final payload = candidate.read<String>('payload_json');
    final version = candidate.readNullable<int>('base_row_version');
    if (version == null || version < 1) {
      return false;
    }

    final confirmed = await _api.confirmOrphanMockAppointmentAbsent(
      businessId, orphanMockAppointmentId,
    );
    if (!confirmed) {
      return false;
    }

    var retired = false;
    await _database.transaction(() async {
      final now = await _database.customSelect(
        'SELECT * FROM sync_outbox WHERE id=? AND business_id=? AND entity_id=?',
        variables: [
          Variable<int>(queueId), Variable<String>(businessId),
          const Variable<String>(orphanMockAppointmentId),
        ],
      ).get();
      final current = await _database.customSelect(
        """SELECT id FROM local_appointments
           WHERE business_id=? AND id=? AND sync_state='pending_delete'
             AND status='arrived' AND request_id IS NULL LIMIT 1""",
        variables: [
          Variable<String>(businessId),
          const Variable<String>(orphanMockAppointmentId),
        ],
      ).get();
      final others = await _database.customSelect(
        'SELECT id FROM sync_outbox WHERE business_id=? AND entity_id=?',
        variables: [
          Variable<String>(businessId),
          const Variable<String>(orphanMockAppointmentId),
        ],
      ).get();
      if (current.length != 1 || now.length != 1 ||
          others.length != 1 ||
          now.single.read<String>('entity_type') != 'appointment_delete' ||
          now.single.read<String>('operation') != 'delete' ||
          !const {'pending','conflict'}
              .contains(now.single.read<String>('state')) ||
          now.single.read<String>('payload_json') != payload ||
          now.single.readNullable<int>('base_row_version') != version) {
        return;
      }
      await _database.customStatement(
        'DELETE FROM sync_outbox WHERE business_id=? AND id=?',
        [businessId, queueId],
      );
      await _database.customStatement(
        'DELETE FROM local_appointments WHERE business_id=? AND id=?',
        [businessId, orphanMockAppointmentId],
      );
      retired = true;
    });
    if (retired) {
      _syncEvents.add(businessId);
    }
    return retired;
  }

  /// Hide the appointment and supersede its queued edits in the same commit.
  /// The server identifies a provisional appointment by its original create.
  Future<void> queueOwnerDeletion(
    String businessId, String appointmentId, {
    required bool isOwner,
    void Function()? assertAuthorized,
  }) async {
    if (!isOwner) throw StateError('Only the owner can delete appointments.');
    assertAuthorized?.call();
    await _database.transaction(() async {
      final row = await _database.customSelect(
        'SELECT job_id,request_id,sync_state FROM local_appointments '
        'WHERE business_id=? AND id=?',
        variables: [Variable(businessId), Variable(appointmentId)],
      ).getSingleOrNull();
      if (row == null || row.read<String>('sync_state') == 'pending_delete') return;
      if (row.data['job_id'] != null || row.data['request_id'] != null) {
        throw StateError('Delete this appointment through its linked record.');
      }
      final local = appointmentId.startsWith('local-appointment-');
      final current = await _database.customSelect(
        "SELECT entity_type,payload_json FROM sync_outbox WHERE business_id=? "
        "AND entity_id=? AND entity_type IN ('appointment_create','appointment_checkin')",
        variables: [Variable(businessId), Variable(appointmentId)],
      ).get();
      if (current.any((op) => op.read<String>('entity_type') == 'appointment_checkin')) {
        throw StateError('This appointment has a queued check-in.');
      }
      final create = current.where(
        (op) => op.read<String>('entity_type') == 'appointment_create',
      ).singleOrNull;
      final createOperation = create == null ? null
          : (jsonDecode(create.read<String>('payload_json')) as Map)['operation_id'];
      if (local && createOperation is! String) {
        throw StateError('The appointment creation identity is unavailable.');
      }
      await _database.customStatement(
        "DELETE FROM sync_outbox WHERE business_id=? AND entity_id=? "
        "AND entity_type IN ('appointment_create','appointment_edit','appointment_cancel','appointment_no_show')",
        [businessId, appointmentId],
      );
      await _database.customStatement(
        """INSERT INTO sync_outbox
          (business_id,entity_type,entity_id,operation,payload_json,state,created_at)
          VALUES (?,'appointment_delete',?,'delete',?,'pending',?)""",
        [businessId, appointmentId, jsonEncode({
          'identity_delete': true,
          'appointment_id': local ? null : appointmentId,
          'create_operation': local ? createOperation : null,
        }), _unix(DateTime.now().toUtc())],
      );
      await _ensureAppointmentDeletionIds();
      await _database.customStatement(
        'INSERT OR IGNORE INTO local_appointment_deletion_ids_v1 VALUES (?,?)',
        [businessId, appointmentId],
      );
      await _database.customStatement(
        "UPDATE local_appointments SET sync_state='pending_delete',can_check_in=0 "
        "WHERE business_id=? AND id=?",
        [businessId, appointmentId],
      );
      assertAuthorized?.call();
    });
    _syncEvents.add(businessId);
  }

  /// Stage owner-only deletion of a synchronized, unlinked appointment.
  /// A local tombstone prevents sync pulls from resurrecting it.
  Future<void> queueDeleteSynced(
    String businessId, String appointmentId, {
    required bool isOwner,
  }) async {
    if (!isOwner) throw StateError('Only the owner can delete appointments.');
    await _database.transaction(() async {
      final rows=await _database.customSelect(
        'SELECT * FROM local_appointments WHERE business_id=? AND id=?',
        variables:[Variable<String>(businessId),Variable<String>(appointmentId)],
      ).get();
      if (rows.length!=1) throw StateError('Appointment not cached.');
      final row=rows.single;
      if (row.read<String>('sync_state')!='synced' ||
          row.readNullable<String>('job_id')!=null ||
          row.readNullable<String>('request_id')!=null) {
        throw StateError('Resolve sync or linked records before deleting.');
      }
      await _database.customStatement(
        """INSERT INTO sync_outbox
          (business_id,entity_type,entity_id,operation,payload_json,
           base_row_version,state,attempt_count,created_at)
          VALUES (?,'appointment_delete',?,'delete',?,?,'pending',0,?)""",
        [businessId,appointmentId,jsonEncode({
          'operation_id':_uuidV4(),
          'appointment_id':appointmentId,
        }),row.readNullable<int>('row_version'),
         _unix(DateTime.now().toUtc())],
      );
      await _database.customStatement(
        """UPDATE local_appointments SET sync_state='pending_delete',
           can_check_in=0 WHERE business_id=? AND id=?""",
        [businessId,appointmentId],
      );
    });
    _syncEvents.add(businessId);
  }

  /// Owner-only deletion before first upload: remove the cached appointment
  /// and its unsent create operation in one transaction. Never delete an
  /// already-attempted create because the server may have accepted it.
  Future<void> deletePendingCreate(
    String businessId, String appointmentId, {
    required bool isOwner,
  }) async {
    if (!isOwner) throw StateError('Only the owner can delete appointments.');
    if (!appointmentId.startsWith('local-appointment-')) {
      throw StateError('Synced appointments require server-side deletion.');
    }
    await _database.transaction(() async {
      final records = await _database.customSelect(
        'SELECT job_id FROM local_appointments WHERE business_id=? AND id=?',
        variables: [Variable<String>(businessId),
                    Variable<String>(appointmentId)],
      ).get();
      if (records.length != 1 ||
          records.single.readNullable<String>('job_id') != null) {
        throw StateError('Linked or missing appointments cannot be deleted.');
      }
      final queue = await _database.customSelect(
        """SELECT id,attempt_count,last_attempt_at FROM sync_outbox
           WHERE business_id=? AND entity_id=?
           AND entity_type='appointment_create' AND state='pending'""",
        variables: [Variable<String>(businessId),
                    Variable<String>(appointmentId)],
      ).get();
      if (queue.length != 1 || queue.single.read<int>('attempt_count') != 0 ||
          queue.single.readNullable<int>('last_attempt_at') != null) {
        throw StateError('Appointment creation may already have reached server.');
      }
      await _ensureWebsiteBookings();
      await _database.customStatement(
        "DELETE FROM local_website_bookings WHERE business_id=? "
        "AND ('local-appointment-' || operation_id)=?",
        [businessId, appointmentId],
      );
      await _database.customStatement(
        'DELETE FROM sync_outbox WHERE id=?',
        [queue.single.read<int>('id')],
      );
      await _database.customStatement(
        'DELETE FROM local_appointments WHERE business_id=? AND id=?',
        [businessId,appointmentId],
      );
    });
    _syncEvents.add(businessId);
  }

  /// Reassign an appointment that has never been uploaded. Both its cached
  /// record and original create payload change in the same transaction.
  Future<void> reassignPendingCreate(
    String businessId, String appointmentId, {
    required String customerId,
    String? vehicleId,
  }) async {
    if (!appointmentId.startsWith('local-appointment-') ||
        customerId.trim().isEmpty) {
      throw ArgumentError('A pending appointment and customer are required.');
    }
    await _database.transaction(() async {
      final records = await _database.customSelect(
        """SELECT job_id FROM local_appointments
           WHERE business_id=? AND id=? LIMIT 1""",
        variables: [Variable<String>(businessId),
                    Variable<String>(appointmentId)],
      ).get();
      if (records.length != 1 ||
          records.single.readNullable<String>('job_id') != null) {
        throw StateError('Appointment is missing or linked to a Job.');
      }
      final queue = await _database.customSelect(
        """SELECT id,payload_json,attempt_count,last_attempt_at
           FROM sync_outbox WHERE business_id=? AND entity_id=?
           AND entity_type='appointment_create' AND state='pending' LIMIT 1""",
        variables: [Variable<String>(businessId),
                    Variable<String>(appointmentId)],
      ).get();
      if (queue.length != 1 ||
          queue.single.read<int>('attempt_count') != 0 ||
          queue.single.readNullable<int>('last_attempt_at') != null) {
        throw StateError('Appointment creation has started synchronizing.');
      }
      final data = Map<String,dynamic>.from(
        jsonDecode(queue.single.read<String>('payload_json')) as Map);
      await _checkCachedVehicleAssociation(businessId,customerId,vehicleId);
      data['customer_id'] = customerId;
      data['vehicle_id'] = vehicleId;
      await _database.customStatement(
        'UPDATE sync_outbox SET payload_json=? WHERE id=?',
        [jsonEncode(data),queue.single.read<int>('id')],
      );
      await _database.customStatement(
        """UPDATE local_appointments SET customer_id=?,vehicle_id=?,
           customer_name=NULL,vehicle_label=NULL,
           vehicle_year=NULL,vehicle_make=NULL,vehicle_model=NULL
           WHERE business_id=? AND id=?""",
        [customerId,vehicleId,businessId,appointmentId],
      );
    });
    _syncEvents.add(businessId);
  }

  /// First stage of offline appointment editing. This records the complete
  /// requested edit atomically with its base revision. It does not attempt
  /// network writes; a server conflict-aware replay is required before this
  /// can be exposed as a completed UI workflow.
  /// Reject vehicle selections not linked to the selected local customer.
  Future<void> _checkCachedVehicleAssociation(
    String businessId, String customerId, String? vehicleId,
  ) async {
    if (vehicleId == null) return;
    final rows = await _database.customSelect(
      """SELECT 1 FROM local_customer_vehicles
         WHERE business_id=? AND customer_id=? AND vehicle_id=? LIMIT 1""",
      variables: [
        Variable<String>(businessId),Variable<String>(customerId),
        Variable<String>(vehicleId),
      ],
    ).get();
    if (rows.isEmpty) {
      throw StateError('Selected vehicle is not associated with this customer.');
    }
  }

  Future<void> queueEdit(
    String businessId,
    String appointmentId, {
    required String title,
    String? description,
    required DateTime startsAt,
    required DateTime endsAt,
    String? employeeId,
    String? customerId,
    String? vehicleId,
    required bool isOwner,
  }) async {
    if (!endsAt.isAfter(startsAt)) {
      throw ArgumentError('Appointment end must follow start.');
    }
    if (title.trim().isEmpty) {
      throw ArgumentError('Appointment title is required.');
    }
    await _database.transaction(() async {
      final rows = await _database.customSelect(
        'SELECT * FROM local_appointments WHERE business_id=? AND id=? LIMIT 1',
        variables: [Variable<String>(businessId), Variable<String>(appointmentId)],
      ).get();
      if (rows.isEmpty) {
        throw StateError('Appointment is not cached on this device.');
      }
      final row = rows.single;
      if (appointmentId.startsWith('local-appointment-')) {
        final creates = await _database.customSelect(
          """SELECT id,payload_json,attempt_count,last_attempt_at
             FROM sync_outbox WHERE business_id=? AND entity_id=?
             AND entity_type='appointment_create' AND state='pending'
             LIMIT 1""",
          variables: [Variable<String>(businessId),
                      Variable<String>(appointmentId)],
        ).get();
        if (creates.length != 1 ||
            creates.single.read<int>('attempt_count') > 0 ||
            creates.single.readNullable<int>('last_attempt_at') != null) {
          throw StateError('Appointment creation is already synchronizing.');
        }
        final pendingCreate = Map<String,dynamic>.from(
          jsonDecode(creates.single.read<String>('payload_json')) as Map);
        pendingCreate['title'] = title.trim();
        pendingCreate['description'] = description;
        pendingCreate['starts_at'] = startsAt.toUtc().toIso8601String();
        pendingCreate['ends_at'] = endsAt.toUtc().toIso8601String();
        pendingCreate['employee_id'] = employeeId;
        await _database.customStatement(
          'UPDATE sync_outbox SET payload_json=? WHERE id=?',
          [jsonEncode(pendingCreate),creates.single.read<int>('id')],
        );
        await _database.customStatement(
          """UPDATE local_appointments SET title=?,description=?,starts_at=?,
             ends_at=?,employee_id=? WHERE business_id=? AND id=?""",
          [title.trim(),description,_unix(startsAt),_unix(endsAt),
           employeeId,businessId,appointmentId],
        );
        return;
      }
      final syncState = row.read<String>('sync_state');
      if (syncState == 'conflict') {
        throw StateError('Resolve the synchronization conflict first.');
      }
      final queued = await _database.customSelect(
        """SELECT id, payload_json, attempt_count, last_attempt_at
           FROM sync_outbox WHERE business_id=? AND entity_id=?
           AND entity_type='appointment_edit' AND state='pending'
           ORDER BY id LIMIT 1""",
        variables: [Variable<String>(businessId),
                    Variable<String>(appointmentId)],
      ).get();
      if (syncState != 'synced' && queued.isEmpty) {
        throw StateError('An unfinished appointment operation needs review.');
      }
      if (queued.isNotEmpty &&
          (queued.single.read<int>('attempt_count') > 0 ||
           queued.single.readNullable<int>('last_attempt_at') != null)) {
        throw StateError(
          'This edit may already have reached the server. Sync before editing again.',
        );
      }
      if (!isOwner &&
          (row.read<String>('status') != 'confirmed' ||
           row.readNullable<String>('job_id') != null)) {
        throw StateError('Owner access required for this appointment.');
      }
      final oldCustomer = row.read<String>('customer_id');
      final oldVehicle = row.readNullable<String>('vehicle_id');
      final selectedCustomer = customerId ?? oldCustomer;
      final selectedVehicle = customerId == null ? oldVehicle : vehicleId;
      final reassigned = selectedCustomer != oldCustomer ||
          selectedVehicle != oldVehicle;
      if (reassigned) {
        await _checkCachedVehicleAssociation(
          businessId,selectedCustomer,selectedVehicle,
        );
      }
      if (reassigned && row.readNullable<String>('job_id') != null) {
        throw StateError('Cannot reassign an appointment linked to a Job.');
      }
      final existingPayload = queued.isEmpty
          ? null
          : Map<String, dynamic>.from(
              jsonDecode(queued.single.read<String>('payload_json')) as Map);
      final op = existingPayload?['operation_id']?.toString() ??
          _operationId('appointment-edit');
      final payload = jsonEncode({
        'operation_id': op,
        'appointment_id': appointmentId,
        if (reassigned || existingPayload?['customer_id'] != null)
          'customer_id': selectedCustomer,
        if (reassigned || existingPayload?['customer_id'] != null)
          'vehicle_id': selectedVehicle,
        'title': title.trim(),
        'description': description,
        'starts_at': startsAt.toUtc().toIso8601String(),
        'ends_at': endsAt.toUtc().toIso8601String(),
        'employee_id': employeeId,
      });
      if (queued.isEmpty) {
        await _database.customStatement(
          """INSERT INTO sync_outbox (
            business_id,entity_type,entity_id,operation,payload_json,
            base_row_version,state,attempt_count,created_at,last_attempt_at,last_error
          ) VALUES (?, 'appointment_edit', ?, 'update', ?, ?, 'pending', 0, ?, NULL, NULL)""",
          [businessId, appointmentId, payload,
           row.readNullable<int>('row_version'), _unix(DateTime.now().toUtc())],
        );
      } else {
        // This UUID has not been attempted, so replacing its payload cannot
        // cause a mismatched retry of an already accepted server operation.
        await _database.customStatement(
          'UPDATE sync_outbox SET payload_json=? WHERE id=?',
          [payload, queued.single.read<int>('id')],
        );
      }
      await _database.customStatement(
        """UPDATE local_appointments SET title=?,description=?,starts_at=?,
          ends_at=?,employee_id=?,customer_id=?,vehicle_id=?,
          sync_state='pending' WHERE business_id=? AND id=?""",
        [
          title.trim(), description, _unix(startsAt), _unix(endsAt),
          employeeId, selectedCustomer, selectedVehicle,
          businessId, appointmentId,
        ],
      );
    });
  }

  Future<void> queueCheckIn(
    String businessId,
    String appointmentId, {
    bool allowServerJob = true,
  }) async {
    await _database.transaction(() async {
      final rows = await _database.customSelect(
        '''
        SELECT *
        FROM local_appointments
        WHERE business_id = ? AND id = ?
        LIMIT 1
        ''',
        variables: [
          Variable<String>(businessId),
          Variable<String>(appointmentId),
        ],
      ).get();

      if (rows.isEmpty) {
        throw StateError('Appointment is not available on this device.');
      }

      final appointment = rows.first;
      final syncState = appointment.read<String>('sync_state');
      if (syncState == 'conflict' || syncState == 'pending_delete') {
        throw StateError(
          'Resolve the pending appointment change before checking in.',
        );
      }

      final jobId = appointment.readNullable<String>('job_id');
      if (jobId != null && jobId.isNotEmpty) {
        throw StateError('This appointment is already linked to a job.');
      }

      final status = appointment.read<String>('status');
      if (status == 'cancelled' || status == 'no_show') {
        throw StateError('This appointment cannot be checked in.');
      }

      final pendingCreate = syncState == 'pending' &&
          appointmentId.startsWith('local-appointment-');
      if (appointment.read<int>('can_check_in') != 1 && !pendingCreate) {
        throw StateError(
          'This account does not have permission to check in the appointment.',
        );
      }

      final existing = await _database.customSelect(
        '''
        SELECT id, payload_json
        FROM sync_outbox
        WHERE business_id = ?
          AND entity_type = 'appointment_checkin'
          AND entity_id = ?
          AND state = 'pending'
        ORDER BY id
        LIMIT 1
        ''',
        variables: [
          Variable<String>(businessId),
          Variable<String>(appointmentId),
        ],
      ).get();

      if (existing.isNotEmpty && !allowServerJob) {
        await _database.customStatement(
          r"""UPDATE sync_outbox SET payload_json=json_set(
             payload_json,'$.allow_server_job',json('false')) WHERE id=?""",
          [existing.single.read<int>('id')],
        );
      }
      if (existing.isEmpty) {
        if (syncState == 'pending') {
          final prerequisite = await _database.customSelect(
            """SELECT 1 FROM sync_outbox WHERE business_id=? AND entity_id=?
               AND entity_type=? AND state IN ('pending','inflight') LIMIT 1""",
            variables: [Variable(businessId), Variable(appointmentId),
              Variable(pendingCreate ? 'appointment_create' : 'appointment_edit')],
          ).getSingleOrNull();
          if (prerequisite == null) {
            throw StateError('Resolve pending appointment changes first.');
          }
        }
        final operationId = _operationId('checkin');
        await _database.customStatement(
          '''
          INSERT INTO sync_outbox (
            business_id, entity_type, entity_id, operation,
            payload_json, base_row_version, state, attempt_count,
            created_at, last_attempt_at, last_error
          ) VALUES (
            ?, 'appointment_checkin', ?, 'checkin', ?, ?,
            'pending', 0, ?, NULL, NULL
          )
          ''',
          [
            businessId,
            appointmentId,
            jsonEncode({
              'operation_id': operationId,
              'appointment_id': appointmentId,
              'allow_server_job': allowServerJob,
            }),
            appointment.readNullable<int>('row_version'),
            _unix(DateTime.now().toUtc()),
          ],
        );
      }

      await _database.customStatement(
        '''
        UPDATE local_appointments
        SET sync_state = 'pending'
        WHERE business_id = ? AND id = ?
        ''',
        [businessId, appointmentId],
      );
    });
  }

  /// Staff can open the linked job as soon as this transaction commits.
  Future<String> queueLocalJobCheckIn(
    String businessId,
    String appointmentId, {
    String? existingJobId,
  }) async {
    final jobId = await _database.transaction(() async {
      final appointment = await _database.customSelect(
        '''SELECT a.*, c.display_name, v.year, v.make, v.model
           FROM local_appointments a
           LEFT JOIN local_customers c ON c.business_id=a.business_id AND c.id=a.customer_id
           LEFT JOIN local_vehicles v ON v.business_id=a.business_id AND v.id=a.vehicle_id
           WHERE a.business_id=? AND a.id=?''',
        variables: [Variable(businessId), Variable(appointmentId)],
      ).getSingleOrNull();
      if (appointment == null) {
        throw StateError('Appointment is not available on this device.');
      }
      final linked = appointment.readNullable<String>('job_id');
      if (linked != null && linked.isNotEmpty) return linked;

      await queueCheckIn(businessId, appointmentId);
      final customerId = appointment.read<String>('customer_id');
      final vehicleId = appointment.readNullable<String>('vehicle_id');
      final String jobId;
      if (existingJobId != null) {
        if (await LocalJobRetirement.isJobBlocked(
          _database, businessId, existingJobId,
        )) {
          throw StateError('This job is unavailable on this device.');
        }
        final existing = await _database.customSelect(
          '''SELECT 1 FROM local_jobs WHERE business_id=? AND id=?
             AND customer_id=? AND vehicle_id IS ? AND access_scope='full' ''',
          variables: [Variable(businessId), Variable(existingJobId),
            Variable(customerId), Variable<String>(vehicleId)],
        ).getSingleOrNull();
        if (existing == null) {
          throw StateError('Choose a saved job for this customer and vehicle.');
        }
        jobId = existingJobId;
      } else {
        final vehicle = ['year', 'make', 'model']
            .map((key) => appointment.data[key]?.toString().trim() ?? '')
            .where((value) => value.isNotEmpty)
            .join(' ');
        jobId = await OfflineJobAdminService(database: _database).queueJobCreate(
          businessId,
          customerId: customerId,
          customerName: appointment.readNullable<String>('display_name') ??
              appointment.readNullable<String>('customer_name') ?? '',
          vehicleId: vehicleId,
          vehicleLabel: appointment.readNullable<String>('vehicle_label') ??
              vehicle,
          title: appointment.read<String>('title'),
          requestedWork: appointment.readNullable<String>('description'),
          employeeId: appointment.readNullable<String>('employee_id'),
          employeeName: appointment.readNullable<String>('mechanic_name'),
        );
      }
      final prior = await _database.customSelect(
        """SELECT id,base_row_version FROM sync_outbox WHERE business_id=?
           AND entity_id=? AND entity_type='appointment_checkin' AND state='pending'""",
        variables: [Variable(businessId), Variable(appointmentId)],
      ).getSingle();
      await _database.customStatement(
        '''INSERT INTO sync_outbox (
             business_id,entity_type,entity_id,operation,payload_json,
             base_row_version,state,attempt_count,created_at)
           VALUES (?,'appointment_checkin',?,'checkin',?,?,'pending',0,?)''',
        [businessId, appointmentId, jsonEncode({
          'operation_id': _operationId('checkin-local-job'),
          'appointment_id': appointmentId,
          'job_id': jobId,
          'create_job': existingJobId == null,
        }), prior.readNullable<int>('base_row_version'),
          _unix(DateTime.now().toUtc())],
      );
      // Isolate the replacement from a legacy request already in flight.
      await _database.customStatement(
        'DELETE FROM sync_outbox WHERE id=?', [prior.read<int>('id')],
      );
      await _database.customStatement(
        """UPDATE local_appointments SET job_id=?,status='arrived',can_check_in=0
           WHERE business_id=? AND id=?""",
        [jobId, businessId, appointmentId],
      );
      return jobId;
    });
    _database.notifyUpdates({
      const TableUpdate('local_appointments'),
      const TableUpdate('local_jobs'),
    });
    _syncEvents.add(businessId);
    return jobId;
  }

  /// Atomically retain the acknowledged appointment in the local list.
  /// Kept separate so diagnostics can exercise the real SQLite transition.
  Future<void> acknowledgeCreatedAppointment(
    String businessId, String localId, String serverId, int queueId, {
    int serverVersion = 1,
  }) async {
    if (serverId.isEmpty || serverId.startsWith('local-')) {
      throw StateError('A permanent appointment ID is required.');
    }
    await _database.transaction(() async {
      await LocalJobQuarantine.assertReplayAllowed(
        _database, businessId, outboxId: queueId,
      );
      final provisional = await _database.customSelect(
        'SELECT status FROM local_appointments WHERE business_id=? AND id=?',
        variables: [Variable(businessId), Variable(localId)],
      ).getSingleOrNull();
      final noShow = provisional?.read<String>('status') == 'no_show';
      final existing = await _database.customSelect(
        'SELECT id FROM local_appointments WHERE business_id=? AND id=?',
        variables: [Variable<String>(businessId), Variable<String>(serverId)],
      ).get();
      if (existing.isNotEmpty) {
        await _database.customStatement(
          'DELETE FROM local_appointments WHERE business_id=? AND id=?',
          [businessId,localId],
        );
      } else {
        await _database.customStatement(
          """UPDATE local_appointments SET id=?,sync_state='synced',
             row_version=? WHERE business_id=? AND id=?""",
          [serverId,serverVersion,businessId,localId],
        );
      }
      if (noShow) {
        await _enqueueTerminalStatus(businessId, serverId, serverVersion,
            status: 'no_show', entityType: 'appointment_no_show', operation: 'no_show');
        await _database.customStatement(
          "UPDATE local_appointments SET status='no_show',sync_state='pending', "
          'can_check_in=0 WHERE business_id=? AND id=?', [businessId,serverId],
        );
      } else {
        // Keep the check-in queued behind its appointment, including the
        // original operation ID used by the server to deduplicate retries.
        final checkIn = await _database.customSelect(
          """SELECT id, payload_json FROM sync_outbox WHERE business_id=?
             AND entity_type='appointment_checkin' AND entity_id=?
             AND state='pending' LIMIT 1""",
          variables: [Variable(businessId), Variable(localId)],
        ).getSingleOrNull();
        if (checkIn != null) {
          final payload = Map<String, dynamic>.from(
            jsonDecode(checkIn.read<String>('payload_json')) as Map,
          );
          payload['appointment_id'] = serverId;
          await _database.customStatement(
            """UPDATE sync_outbox SET entity_id=?, payload_json=?, base_row_version=?
               WHERE id=?""",
            [serverId, jsonEncode(payload), serverVersion, checkIn.read<int>('id')],
          );
          final jobId = payload['job_id']?.toString();
          await _database.customStatement(
            """UPDATE local_appointments SET sync_state='pending',
               job_id=coalesce(?,job_id),
               status=CASE WHEN ? IS NOT NULL THEN 'arrived' ELSE status END,
               can_check_in=CASE WHEN ? IS NOT NULL THEN 0 ELSE can_check_in END
               WHERE business_id=? AND id=?""",
            [jobId, jobId, jobId, businessId, serverId],
          );
        }
      }
      await _database.customStatement(
        'DELETE FROM sync_outbox WHERE id=? AND business_id=?',
        [queueId,businessId],
      );
    });
  }

  /// Do not send an appointment while its referenced customer or vehicle is
  /// still a local-only record. A dependent appointment stays safely queued.
  Future<bool> dependenciesReadyForCreate(
    String businessId, String customerId, String? vehicleId,
  ) async {
    if (customerId.startsWith('local-') ||
        (vehicleId?.startsWith('local-') ?? false)) {
      return false;
    }
    final customers=await _database.customSelect(
      'SELECT sync_state FROM local_customers WHERE business_id=? AND id=?',
      variables:[Variable<String>(businessId),Variable<String>(customerId)],
    ).get();
    if (customers.isNotEmpty &&
        customers.single.read<String>('sync_state') != 'synced') {
      return false;
    }
    if (vehicleId != null) {
      final vehicles=await _database.customSelect(
        'SELECT sync_state FROM local_vehicles WHERE business_id=? AND id=?',
        variables:[Variable<String>(businessId),Variable<String>(vehicleId)],
      ).get();
      if (vehicles.isNotEmpty &&
          vehicles.single.read<String>('sync_state') != 'synced') {
        return false;
      }
    }
    return true;
  }

  /// Send never-synchronized creations before queued edits/check-ins.
  /// A retry retains the original operation ID until the server confirms it.
  Future<void> flushCreates(String businessId) async {
    final rows = await _database.customSelect(
      """SELECT * FROM sync_outbox WHERE business_id=?
         AND entity_type='appointment_create'
         AND state IN ('pending','inflight') ORDER BY id""",
      variables: [Variable<String>(businessId)],
    ).get();
    for (final row in rows) {
      final queueId = row.read<int>('id');
      final localId = row.read<String>('entity_id');
      final data = Map<String,dynamic>.from(
        jsonDecode(row.read<String>('payload_json')) as Map);
      try {
        await LocalJobQuarantine.assertReplayAllowed(
          _database, businessId, outboxId: queueId,
        );
        if (!await dependenciesReadyForCreate(
            businessId,data['customer_id'].toString(),
            data['vehicle_id']?.toString())) {
          // Keep the create operation untouched for a later sync cycle.
          break;
        }
        final serverId = await LocalJobQuarantine.guardReplay(
          _database,
          businessId,
          () => _api.syncOfflineAppointmentCreate(
            businessId,
            operationId: data['operation_id'].toString(),
            customerId: data['customer_id'].toString(),
            vehicleId: data['vehicle_id']?.toString(),
            title: data['title'].toString(),
            description: data['description']?.toString(),
            startsAt: DateTime.parse(data['starts_at'].toString()),
            endsAt: DateTime.parse(data['ends_at'].toString()),
            employeeId: data['employee_id']?.toString(),
          ),
          outboxId: queueId,
        );
        if (serverId.isEmpty) {
          throw StateError('Server did not return appointment identity.');
        }
        var acceptedVersion = 1;
        if (data['cancel_after_create'] == true) {
          // A cancelled newly-created appointment has a newer row_version
          // than the initial create; keep that authoritative revision.
          acceptedVersion = await LocalJobQuarantine.guardReplay(
            _database,
            businessId,
            () => _api.syncOfflineAppointmentCancel(
              businessId, serverId,
              operationId: data['operation_id'].toString(),
              baseVersion: 1,
            ),
            outboxId: queueId,
          );
        }
        await acknowledgeCreatedAppointment(
          businessId, localId, serverId, queueId,
          serverVersion: acceptedVersion,
        );
        // Ensure the new record is fetched on the normal sync pull.
        _syncEvents.add(businessId);
      } catch (error) {
        if (error is LocalJobQuarantineException) rethrow;
        await _database.customStatement(
          """UPDATE sync_outbox SET attempt_count=attempt_count+1,
            last_attempt_at=?,last_error=? WHERE id=?""",
          [_unix(DateTime.now().toUtc()),error.toString(),queueId],
        );
        break;
      }
    }
  }

  /// Replay owner-authorized deletion; retain tombstone on network errors,
  /// and retain conflict state for manual resolution of stale revisions.
  Future<void> flushDeletes(String businessId) async {
    final rows=await _database.customSelect(
      """SELECT * FROM sync_outbox WHERE business_id=?
         AND entity_type='appointment_delete' AND state='pending' ORDER BY id""",
      variables:[Variable<String>(businessId)],
    ).get();
    for (final row in rows) {
      final queueId=row.read<int>('id');
      final appointmentId=row.read<String>('entity_id');
      final payload=Map<String,dynamic>.from(
        jsonDecode(row.read<String>('payload_json')) as Map);
      try {
        await LocalJobQuarantine.assertReplayAllowed(
          _database, businessId, outboxId: queueId,
        );
        String? canonicalId;
        if (payload['identity_delete'] == true) {
          canonicalId = await LocalJobQuarantine.guardReplay(
            _database,
            businessId,
            () => _api.deleteAppointmentIdentity(
              businessId,
              appointmentId: payload['appointment_id'] as String?,
              createOperation: payload['create_operation'] as String?,
            ),
            outboxId: queueId,
          );
        } else {
          final deleted = await LocalJobQuarantine.guardReplay(
            _database,
            businessId,
            () => _api.syncOfflineAppointmentDelete(
              businessId, appointmentId,
              operationId: payload['operation_id'].toString(),
              baseVersion: row.read<int>('base_row_version'),
            ),
            outboxId: queueId,
          );
          if (!deleted) throw StateError('Server did not acknowledge deletion.');
        }
        await _database.transaction(() async {
          await LocalJobQuarantine.assertReplayAllowed(
            _database, businessId, outboxId: queueId,
          );
          if (payload['identity_delete'] == true && canonicalId != null) {
            await _ensureAppointmentDeletionIds();
            await _database.customStatement(
              'INSERT OR IGNORE INTO local_appointment_deletion_ids_v1 VALUES (?,?)',
              [businessId, canonicalId],
            );
          }
          await _database.customStatement(
            'DELETE FROM local_appointments WHERE business_id=? AND id IN (?,?)',
            [businessId, appointmentId, canonicalId ?? appointmentId],
          );
          await _database.customStatement(
            'DELETE FROM sync_outbox WHERE id=?',[queueId],
          );
        });
        _syncEvents.add(businessId);
      } catch (error) {
        if (error is LocalJobQuarantineException) rethrow;
        final message=error.toString();
        final conflict=isSyncVersionConflict(error) ||
          (payload['identity_delete'] == true && message.contains('23514')) ||
          message.contains('Appointment changed on another device') ||
          // A previously deleted appointment cannot be deleted again with
          // the stale local revision. Stop infinite replay; keep the local
          // deletion tombstone and queue entry for Owner reconciliation.
          message.contains('Appointment missing or deleted by another operation');
        await _database.transaction(() async {
          await _database.customStatement(
            """UPDATE sync_outbox SET state=?,attempt_count=attempt_count+1,
               last_attempt_at=?,last_error=? WHERE id=?""",
            [conflict ? 'conflict':'pending',
             _unix(DateTime.now().toUtc()),message,queueId],
          );
          // Preserve pending_delete tombstone even on a server conflict.
          // The outbox 'conflict' state signals owner review; changing the
          // appointment to 'conflict' would resurrect it in the local list.
        });
        break;
      }
    }
  }

  Future<void> flushCancels(String businessId) async {
    await _flushTerminalStatus(businessId, noShow: false);
  }

  static final _noShowFlushes = Expando<Map<String, Future<void>>>();

  Future<void> flushNoShows(String businessId) async {
    if (BriskersConnectionModeController.instance.forceOffline) return;
    final active = _noShowFlushes[_database] ??= {};
    final running = active[businessId];
    if (running != null) return running;
    final replay = _flushTerminalStatus(businessId, noShow: true);
    active[businessId] = replay;
    try {
      await replay;
    } finally {
      active.remove(businessId);
    }
  }

  Future<void> _flushTerminalStatus(String businessId, {required bool noShow}) async {
    final rows=await _database.customSelect(
      """SELECT * FROM sync_outbox WHERE business_id=?
         AND entity_type=? AND state='pending' ORDER BY id""",
      variables:[Variable<String>(businessId), Variable(noShow ? 'appointment_no_show' : 'appointment_cancel')],
    ).get();
    for (final row in rows) {
      final id=row.read<int>('id');
      final appointmentId=row.read<String>('entity_id');
      if (noShow && BriskersConnectionModeController.instance.forceOffline) return;
      final payload=Map<String,dynamic>.from(
        jsonDecode(row.read<String>('payload_json')) as Map);
      try {
        await LocalJobQuarantine.assertReplayAllowed(
          _database, businessId, outboxId: id,
        );
        final version=await LocalJobQuarantine.guardReplay(
          _database,
          businessId,
          () => (noShow ? _api.syncOfflineAppointmentNoShow : _api.syncOfflineAppointmentCancel)(
            businessId,appointmentId,
            operationId:payload['operation_id'].toString(),
            baseVersion:row.read<int>('base_row_version'),
          ),
          outboxId: id,
        );
        await _database.transaction(() async {
          await LocalJobQuarantine.assertReplayAllowed(
            _database, businessId, outboxId: id,
          );
          await _database.customStatement(
            """UPDATE local_appointments SET row_version=?,sync_state='synced'
               WHERE business_id=? AND id=? AND sync_state='pending'""",
            [version,businessId,appointmentId],
          );
          await _database.customStatement(
            'DELETE FROM sync_outbox WHERE id=?',[id],
          );
        });
        _syncEvents.add(businessId);
      } catch (error) {
        if (error is LocalJobQuarantineException) rethrow;
        final message=error.toString();
        final conflict=isSyncVersionConflict(error) ||
          message.contains('Appointment changed on another device');
        await _database.transaction(() async {
          await _database.customStatement(
            """UPDATE sync_outbox SET state=?,attempt_count=attempt_count+1,
               last_attempt_at=?,last_error=? WHERE id=?""",
            [conflict ? 'conflict':'pending',
             _unix(DateTime.now().toUtc()),message,id],
          );
          if (conflict) {
            await _database.customStatement(
              """UPDATE local_appointments SET sync_state='conflict'
                 WHERE business_id=? AND id=?""",
              [businessId,appointmentId],
            );
          }
        });
        if (noShow && conflict) {
          _syncEvents.add(businessId);
          continue;
        }
        break;
      }
    }
  }

  /// Replays offline appointment edits using the authenticated revision-guarded
  /// RPC. A conflict is retained for owner review rather than overwritten.
  Future<void> flushEdits(String businessId) async {
    final rows = await _database.customSelect(
      """SELECT * FROM sync_outbox WHERE business_id=?
         AND entity_type='appointment_edit' AND state='pending' ORDER BY id""",
      variables: [Variable<String>(businessId)],
    ).get();
    for (final row in rows) {
      final outboxId = row.read<int>('id');
      final appointmentId = row.read<String>('entity_id');
      final payload = Map<String, dynamic>.from(
        jsonDecode(row.read<String>('payload_json')) as Map,
      );
      try {
        await LocalJobQuarantine.assertReplayAllowed(
          _database, businessId, outboxId: outboxId,
        );
        // A freshly staged owner deletion may have replaced this queued edit
        // after the batch snapshot was read. Never replay stale edit rows.
        final stillPending = await _database.customSelect(
          """SELECT o.id FROM sync_outbox o
             JOIN local_appointments a
               ON a.business_id=o.business_id AND a.id=o.entity_id
             WHERE o.id=? AND o.business_id=? AND o.entity_id=?
               AND o.entity_type='appointment_edit'
               AND o.state='pending' AND a.sync_state='pending' LIMIT 1""",
          variables: [Variable<int>(outboxId),
            Variable<String>(businessId),
            Variable<String>(appointmentId)],
        ).get();
        if (stillPending.isEmpty) continue;
        final changedCustomer = payload['customer_id']?.toString();
        final changedVehicle = payload['vehicle_id']?.toString();
        final version = changedCustomer != null
            ? await LocalJobQuarantine.guardReplay(
              _database,
              businessId,
              () => _api.syncOfflineAppointmentReassign(
                businessId,appointmentId,
                operationId:payload['operation_id'].toString(),
                baseVersion:row.read<int>('base_row_version'),
                customerId:changedCustomer,vehicleId:changedVehicle,
                title:payload['title'].toString(),
                description:payload['description']?.toString(),
                startsAt:DateTime.parse(payload['starts_at'].toString()),
                endsAt:DateTime.parse(payload['ends_at'].toString()),
                employeeId:payload['employee_id']?.toString(),
              ),
              outboxId: outboxId,
            )
            : await LocalJobQuarantine.guardReplay(
              _database,
              businessId,
              () => _api.syncOfflineAppointmentEdit(
                businessId, appointmentId,
                operationId: payload['operation_id'].toString(),
                baseVersion: row.read<int>('base_row_version'),
                title: payload['title'].toString(),
                description: payload['description']?.toString(),
                startsAt: DateTime.parse(payload['starts_at'].toString()),
                endsAt: DateTime.parse(payload['ends_at'].toString()),
                employeeId: payload['employee_id']?.toString(),
              ),
              outboxId: outboxId,
            );
        await _database.transaction(() async {
          await LocalJobQuarantine.assertReplayAllowed(
            _database, businessId, outboxId: outboxId,
          );
          final pendingEdit = await _database.customSelect(
            "SELECT id FROM sync_outbox WHERE id=? AND state='pending'",
            variables: [Variable(outboxId)],
          ).getSingleOrNull();
          if (pendingEdit == null) return;
          // The edit and check-in are ordered changes to the same revision.
          await _database.customStatement(
            """UPDATE sync_outbox SET base_row_version=? WHERE business_id=?
               AND entity_id=? AND entity_type='appointment_checkin'
               AND state='pending' AND attempt_count=0 AND last_attempt_at IS NULL""",
            [version, businessId, appointmentId],
          );
          await _database.customStatement(
            """UPDATE local_appointments SET row_version=?,
               sync_state=CASE WHEN EXISTS (
                 SELECT 1 FROM sync_outbox o
                 WHERE o.business_id=local_appointments.business_id
                   AND o.entity_id=local_appointments.id
                   AND o.entity_type='appointment_checkin' AND o.state='pending'
               ) THEN 'pending' ELSE 'synced' END WHERE business_id=? AND id=?
               AND sync_state='pending'""",
            [version,businessId,appointmentId],
          );
          await _database.customStatement(
            'DELETE FROM sync_outbox WHERE id=?',
            [outboxId],
          );
        });
        _syncEvents.add(businessId);
      } catch (error) {
        if (error is LocalJobQuarantineException) rethrow;
        final message = error.toString();
        final conflict = isSyncVersionConflict(error) ||
            message.contains('Appointment changed on another device');
        await _database.transaction(() async {
          await _database.customStatement(
            """UPDATE sync_outbox SET state=?,attempt_count=attempt_count+1,
               last_attempt_at=?,last_error=? WHERE id=?""",
            [conflict ? 'conflict' : 'pending',
             _unix(DateTime.now().toUtc()),message,outboxId],
          );
          if (conflict) {
            await _database.customStatement(
              """UPDATE local_appointments SET sync_state='conflict'
                 WHERE business_id=? AND id=?""",
              [businessId,appointmentId],
            );
          }
        });
        break;
      }
    }
  }

  Future<Map<String, String>> flush(
    String businessId, {
    bool requireLocalJob = false,
  }) async {
    final rows = await _database.customSelect(
      '''
      SELECT *
      FROM sync_outbox
      WHERE business_id = ?
        AND entity_type = 'appointment_checkin'
        AND state = 'pending'
      ORDER BY id
      ''',
      variables: [Variable<String>(businessId)],
    ).get();

    final appliedJobs = <String, String>{};

    for (final queued in rows) {
      final queueId = queued.read<int>('id');
      await LocalJobQuarantine.assertReplayAllowed(
        _database, businessId, outboxId: queueId,
      );
      final fresh = await _database.customSelect(
        '''
        SELECT o.*
        FROM sync_outbox o
        JOIN local_appointments a
          ON a.business_id=o.business_id AND a.id=o.entity_id
        WHERE o.id = ? AND o.state = 'pending' AND a.sync_state = 'pending'
          AND o.entity_id NOT LIKE 'local-appointment-%'
          AND NOT EXISTS (
            SELECT 1 FROM sync_outbox edit
            WHERE edit.business_id=o.business_id AND edit.entity_id=o.entity_id
              AND edit.entity_type='appointment_edit' AND edit.state='pending'
          )
        LIMIT 1
        ''',
        variables: [
          Variable<int>(queueId),
        ],
      ).get();

      if (fresh.isEmpty) continue;
      final row = fresh.first;

      try {
        final payload = Map<String, dynamic>.from(
          jsonDecode(row.read<String>('payload_json')) as Map,
        );
        final appointmentId =
            payload['appointment_id']?.toString() ?? '';
        final localJobId = payload['job_id']?.toString();
        final createJob = payload['create_job'] == true;
        final allowServerJob = payload['allow_server_job'];
        // Estimate conversion keeps the provisional job usable until its
        // normal replay remaps both the appointment and the queued link.
        if (localJobId?.startsWith('local-') == true) continue;
        if (localJobId == null && (allowServerJob == false ||
            (requireLocalJob && allowServerJob != true))) {
          // Older staff check-ins need a local job selection before replay.
          continue;
        }
        if (localJobId != null && !createJob) {
          final jobCreate = await _database.customSelect(
            """SELECT 1 FROM sync_outbox WHERE business_id=? AND entity_id=?
               AND entity_type='job_create' AND state IN ('pending','inflight') LIMIT 1""",
            variables: [Variable(businessId), Variable(localJobId)],
          ).getSingleOrNull();
          if (jobCreate != null) continue;
        }
        final response = await LocalJobQuarantine.guardReplay(
          _database,
          businessId,
          () => localJobId == null ? _api.syncCheckInAppointment(
            businessId,
            appointmentId,
            operationId:
                payload['operation_id']?.toString() ?? '',
            expectedRowVersion:
                row.readNullable<int>('base_row_version'),
          ) : _api.syncLocalAppointmentJob(
            businessId, appointmentId,
            jobId: localJobId,
            createJob: createJob,
            expectedRowVersion: row.readNullable<int>('base_row_version'),
          ),
          outboxId: row.read<int>('id'),
        );

        if (response['status'] == 'deferred') continue;
        if (response['status']?.toString() == 'conflict') {
          await _database.transaction(() async {
            await LocalJobQuarantine.assertReplayAllowed(
              _database, businessId, outboxId: row.read<int>('id'),
            );
            await _database.customStatement(
              '''
              UPDATE local_appointments
              SET sync_state = 'conflict'
              WHERE business_id = ? AND id = ? AND EXISTS (
                SELECT 1 FROM sync_outbox WHERE id = ? AND state='pending'
              )
              ''',
              [businessId, appointmentId, queueId],
            );
            await _database.customStatement(
              '''
              UPDATE sync_outbox
              SET state = 'conflict',
                  attempt_count = attempt_count + 1,
                  last_attempt_at = ?,
                  last_error = ?
              WHERE id = ?
              ''',
              [
                _unix(DateTime.now().toUtc()),
                jsonEncode(response),
                row.read<int>('id'),
              ],
            );
          });
          continue;
        }

        final rawAppointment = response['appointment'];
        if (rawAppointment is! Map) {
          throw StateError(
            'Server did not return the checked-in appointment.',
          );
        }

        final jobId = response['job_id']?.toString() ?? '';
        if (localJobId != null && jobId != localJobId) {
          throw StateError('The appointment job was not acknowledged.');
        }
        final applied = await _database.transaction(() async {
          await LocalJobQuarantine.assertReplayAllowed(
            _database, businessId, outboxId: row.read<int>('id'),
          );
          final current = await _database.customSelect(
            "SELECT 1 FROM sync_outbox WHERE id=? AND state='pending'",
            variables: [Variable(queueId)],
          ).getSingleOrNull();
          if (current == null) return false;
          await _applyBundle(
            businessId,
            Map<String, dynamic>.from(rawAppointment),
            force: true,
          );
          if (createJob) {
            await _database.customStatement(
              """DELETE FROM sync_outbox WHERE business_id=? AND entity_id=?
                 AND entity_type='job_create' AND state='pending'""",
              [businessId, jobId],
            );
          }
          await _database.customStatement(
            'DELETE FROM sync_outbox WHERE id = ?',
            [row.read<int>('id')],
          );
          return true;
        });

        if (applied && jobId.isNotEmpty) {
          appliedJobs[appointmentId] = jobId;
          _syncEvents.add(businessId);
        }
      } catch (error) {
        if (error is LocalJobQuarantineException) rethrow;
        await _database.customStatement(
          '''
          UPDATE sync_outbox
          SET attempt_count = attempt_count + 1,
              last_attempt_at = ?,
              last_error = ?
          WHERE id = ?
          ''',
          [
            _unix(DateTime.now().toUtc()),
            error.toString(),
            row.read<int>('id'),
          ],
        );
        break;
      }
    }

    return appliedJobs;
  }

  Future<void> _applyBundle(
    String businessId,
    Map<String, dynamic> appointment, {
    bool force = false,
  }) async {
    final id = appointment['id']?.toString() ?? '';
    if (id.isEmpty) return;

    await _ensureAppointmentDeletionIds();
    final deleted = await _database.customSelect(
      'SELECT 1 FROM local_appointment_deletion_ids_v1 '
      'WHERE business_id=? AND appointment_id=?',
      variables: [Variable(businessId), Variable(id)],
    ).getSingleOrNull();
    if (deleted != null) return;
    final existing = await _database.customSelect(
      '''
      SELECT sync_state
      FROM local_appointments
      WHERE business_id = ? AND id = ?
      LIMIT 1
      ''',
      variables: [
        Variable<String>(businessId),
        Variable<String>(id),
      ],
    ).get();

    if (existing.isNotEmpty) {
      final state = existing.first.read<String>('sync_state');
      // Never resurrect a local deletion, even during forced bootstrap.
      if (state == 'pending_delete') return;
      if (!force && (state == 'pending' || state == 'conflict')) return;
    }

    await _database.customStatement(
      '''
      INSERT INTO local_appointments (
        id, business_id, customer_id, vehicle_id, employee_id,
        job_id, request_id, starts_at, ends_at, status,
        title, description, customer_name, customer_phone_norm,
        vehicle_year, vehicle_make, vehicle_model, vehicle_label,
        mechanic_name, can_check_in, server_updated_at,
        row_version, sync_state
      ) VALUES (
        ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'synced'
      )
      ON CONFLICT(id) DO UPDATE SET
        customer_id=excluded.customer_id,
        vehicle_id=excluded.vehicle_id,
        employee_id=excluded.employee_id,
        job_id=excluded.job_id,
        request_id=excluded.request_id,
        starts_at=excluded.starts_at,
        ends_at=excluded.ends_at,
        status=excluded.status,
        title=excluded.title,
        description=excluded.description,
        customer_name=excluded.customer_name,
        customer_phone_norm=excluded.customer_phone_norm,
        vehicle_year=excluded.vehicle_year,
        vehicle_make=excluded.vehicle_make,
        vehicle_model=excluded.vehicle_model,
        vehicle_label=excluded.vehicle_label,
        mechanic_name=excluded.mechanic_name,
        can_check_in=excluded.can_check_in,
        server_updated_at=excluded.server_updated_at,
        row_version=excluded.row_version,
        sync_state='synced'
      ''',
      [
        id,
        businessId,
        appointment['customer_id']?.toString() ?? '',
        _text(appointment['vehicle_id']),
        _text(appointment['employee_id']),
        _text(appointment['job_id']),
        _text(appointment['request_id']),
        _unix(_date(appointment['starts_at'])),
        _unix(_date(appointment['ends_at'])),
        appointment['status']?.toString() ?? 'confirmed',
        appointment['title']?.toString() ?? 'Appointment',
        _text(appointment['description']),
        _text(appointment['customer']),
        _text(appointment['customer_phone_norm']),
        _int(appointment['vehicle_year']),
        _text(appointment['vehicle_make']),
        _text(appointment['vehicle_model']),
        _text(appointment['vehicle']),
        _text(appointment['mechanic']),
        appointment['can_check_in'] == true ? 1 : 0,
        _unix(_date(appointment['updated_at'])),
        _int(appointment['row_version']),
      ],
    );
  }

  Future<void> _removeAppointment(
    String businessId,
    String appointmentId,
  ) async {
    await _database.customStatement(
      '''
      DELETE FROM sync_outbox
      WHERE business_id = ?
        AND entity_type = 'appointment_checkin'
        AND entity_id = ?
      ''',
      [businessId, appointmentId],
    );
    await _database.customStatement(
      '''
      DELETE FROM local_appointments
      WHERE business_id = ? AND id = ?
      ''',
      [businessId, appointmentId],
    );
  }

  Future<void> _clearCacheOnly(String businessId) async {
    await _database.customStatement(
      'DELETE FROM local_appointments WHERE business_id = ?',
      [businessId],
    );
  }

  Future<void> _clearCacheAndQueue(String businessId) async {
    await _database.customStatement(
      '''
      DELETE FROM sync_outbox
      WHERE business_id = ?
        AND entity_type = 'appointment_checkin'
      ''',
      [businessId],
    );
    await _clearCacheOnly(businessId);
  }

  Future<void> _writeSyncState(
    String businessId, {
    required int? cursor,
    required bool bootstrapped,
    required String? error,
  }) async {
    await _database.customStatement(
      '''
      INSERT INTO local_sync_states (
        business_id, scope, last_server_cursor, last_pull_at,
        last_push_at, last_error, bootstrapped
      ) VALUES (?, ?, ?, ?, NULL, ?, ?)
      ON CONFLICT(business_id, scope) DO UPDATE SET
        last_server_cursor=excluded.last_server_cursor,
        last_pull_at=excluded.last_pull_at,
        last_error=excluded.last_error,
        bootstrapped=excluded.bootstrapped
      ''',
      [
        businessId,
        _scope,
        cursor,
        _unix(DateTime.now().toUtc()),
        error,
        bootstrapped ? 1 : 0,
      ],
    );
  }

  String _operationId(String prefix) {
    final micros = DateTime.now().toUtc().microsecondsSinceEpoch;
    final a = _random.nextInt(0x7fffffff).toRadixString(16);
    final b = _random.nextInt(0x7fffffff).toRadixString(16);
    return '$prefix-$micros-$a-$b';
  }

  String? _text(Object? value) {
    final text = value?.toString();
    if (text == null || text.isEmpty || text == 'null') return null;
    return text;
  }

  int? _int(Object? value) =>
      int.tryParse(value?.toString() ?? '');

  DateTime? _date(Object? value) =>
      DateTime.tryParse(value?.toString() ?? '');

  int? _unix(DateTime? value) =>
      value == null
          ? null
          : value.toUtc().millisecondsSinceEpoch ~/ 1000;
}
