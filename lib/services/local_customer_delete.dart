import 'dart:convert';

import 'package:drift/drift.dart';

import '../local/briskers_local_database.dart';
import 'appointment_sync_service.dart';
import 'local_customer_vehicle_identity.dart';
import 'local_owner_authorization.dart';
import 'local_document_detail_cache.dart';
import 'local_document_sql_store.dart';
import 'local_job_graph_delete.dart';
import 'local_job_work_date.dart';
import 'offline_document_draft_service.dart';
import 'sync_replay_fence.dart';

enum LocalCustomerDeleteGroup {
  profile('Customer profile'),
  vehicles('Vehicles'),
  appointments('Appointments'),
  estimates('Draft estimates'),
  jobs('Jobs');

  const LocalCustomerDeleteGroup(this.label);
  final String label;
}

class LocalCustomerDeletePreview {
  LocalCustomerDeletePreview._(
    this.customerId,
    this._vehicles,
    this._appointments,
    this._estimates,
    this._estimateVehicles,
    this._jobs,
    this._jobPlans,
    this._queue,
    this._snapshot,
  );

  final String customerId;
  final List<QueryRow> _vehicles;
  final List<QueryRow> _appointments;
  final List<QueryRow> _estimates;
  final Set<String> _estimateVehicles;
  final List<QueryRow> _jobs;
  final Map<String, List<Map<String, dynamic>>> _jobPlans;
  final List<QueryRow> _queue;
  final String _snapshot;

  Map<LocalCustomerDeleteGroup, int> get counts => {
    LocalCustomerDeleteGroup.profile: 1,
    if (_vehicles.isNotEmpty) LocalCustomerDeleteGroup.vehicles: _vehicles.length,
    if (_appointments.isNotEmpty)
      LocalCustomerDeleteGroup.appointments: _appointments.length,
    if (_estimates.isNotEmpty) LocalCustomerDeleteGroup.estimates: _estimates.length,
    if (_jobs.isNotEmpty) LocalCustomerDeleteGroup.jobs: _jobs.length,
  };

  String? selectionError(Set<LocalCustomerDeleteGroup> selection) {
    if (selection.isEmpty) return 'Select at least one group.';
    if (!counts.keys.toSet().containsAll(selection)) {
      return 'A selected group is no longer available.';
    }
    if (selection.contains(LocalCustomerDeleteGroup.profile) &&
        !selection.containsAll(counts.keys)) {
      return 'Select all linked records to delete the customer profile.';
    }
    if (selection.contains(LocalCustomerDeleteGroup.vehicles) &&
        !selection.contains(LocalCustomerDeleteGroup.appointments) &&
        _appointments.any((row) => row.data['vehicle_id'] != null)) {
      return 'Select Appointments too. A saved appointment uses one of these vehicles.';
    }
    if (selection.contains(LocalCustomerDeleteGroup.vehicles) &&
        !selection.contains(LocalCustomerDeleteGroup.estimates) &&
        _estimateVehicles.isNotEmpty) {
      return 'Select Draft estimates too. A saved estimate uses one of these vehicles.';
    }
    if (selection.contains(LocalCustomerDeleteGroup.vehicles) &&
        !selection.contains(LocalCustomerDeleteGroup.jobs) &&
        _jobs.any((row) => row.data['vehicle_id'] != null)) {
      return 'Select Jobs too. A saved job uses one of these vehicles.';
    }
    return null;
  }
}

/// Cancels an unsent customer and related creates before they reach the server.
/// A removed outbox row cannot be claimed by the existing sync replay fence.
class LocalCustomerDelete {
  const LocalCustomerDelete(this._db, this._grant);
  final BriskersLocalDatabase _db;
  final LocalOwnerGrant _grant;

  Future<LocalCustomerDeletePreview> preview(String businessId, String customerId) =>
      _db.transaction(() => _read(businessId, customerId));

  Future<void> confirm(
    String businessId,
    LocalCustomerDeletePreview reviewed,
    Set<LocalCustomerDeleteGroup> selection,
  ) {
    final selected = Set<LocalCustomerDeleteGroup>.of(selection);
    return _db.transaction(() async {
      final current = await _read(businessId, reviewed.customerId);
      if (current._snapshot != reviewed._snapshot) {
        throw StateError('The customer records changed. Review them again.');
      }
      final error = current.selectionError(selected);
      if (error != null) throw StateError(error);

      if (selected.contains(LocalCustomerDeleteGroup.estimates)) {
        final drafts = OfflineDocumentDraftService(database: _db);
        for (final row in current._estimates) {
          await drafts.cancelNeverSyncedStandaloneEstimate(
            businessId, row.read<String>('id'),
          );
        }
      }
      if (selected.contains(LocalCustomerDeleteGroup.jobs)) {
        final jobDelete = LocalJobGraphDelete.ownerDirected(_db, ownerGrant: _grant);
        for (final plan in current._jobPlans.entries) {
          await jobDelete.confirm(
            businessId: businessId, jobId: plan.key,
            actorId: _grant.actorId, reviewed: plan.value,
          );
          await _db.customStatement(
            'DELETE FROM local_job_work_dates WHERE business_id=? AND job_id=?',
            [businessId, plan.key],
          );
        }
      }
      final removeIds = <String>{};
      if (selected.contains(LocalCustomerDeleteGroup.appointments)) {
        for (final row in current._appointments) {
          await AppointmentSyncService(database: _db).deletePendingCreate(
            businessId, row.read<String>('id'), isOwner: true,
          );
        }
      }
      if (selected.contains(LocalCustomerDeleteGroup.vehicles)) {
        for (final row in current._vehicles) {
          final id = row.read<String>('id');
          removeIds.add(id);
          await _db.customStatement(
            'DELETE FROM local_customer_vehicles WHERE business_id=? AND customer_id=? AND vehicle_id=?',
            [businessId, current.customerId, id],
          );
          await _db.customStatement(
            'DELETE FROM local_vehicles WHERE business_id=? AND id=?',
            [businessId, id],
          );
        }
      }
      if (selected.contains(LocalCustomerDeleteGroup.profile)) {
        removeIds.add(current.customerId);
        await _db.customStatement(
          'DELETE FROM local_customers WHERE business_id=? AND id=?',
          [businessId, current.customerId],
        );
      }
      for (final row in current._queue) {
        if (removeIds.contains(row.data['entity_id'])) {
          await _db.customStatement(
            'DELETE FROM sync_outbox WHERE business_id=? AND id=?',
            [businessId, row.read<int>('id')],
          );
        }
      }
      _grant.assertValid(businessId, _grant.actorId);
    });
  }

  Future<List<QueryRow>> _query(String sql, List<String> parameters) =>
      _db.customSelect(sql, variables: parameters.map(Variable<String>.new).toList()).get();

  Future<LocalCustomerDeletePreview> _read(String businessId, String customerId) async {
    _grant.assertValid(businessId, _grant.actorId);
    final identity = LocalCustomerVehicleIdentity(_db);
    final customers = await _query(
      'SELECT * FROM local_customers WHERE business_id=? AND id=?',
      [businessId, customerId],
    );
    if (!customerId.startsWith('local-customer-') ||
        await identity.resolve(businessId, customerId) != customerId ||
        customers.singleOrNull?.data['sync_state'] != 'pending') {
      throw StateError('This customer needs server-side deletion.');
    }

    final vehicles = await _query(
      'SELECT v.* FROM local_customer_vehicles l LEFT JOIN local_vehicles v '
      'ON v.business_id=l.business_id AND v.id=l.vehicle_id '
      'WHERE l.business_id=? AND l.customer_id=? ORDER BY l.vehicle_id',
      [businessId, customerId],
    );
    final vehicleIds = <String>{};
    for (final vehicle in vehicles) {
      final id = vehicle.readNullable<String>('id');
      if (id == null || !id.startsWith('local-vehicle-') ||
          vehicle.data['sync_state'] != 'pending' ||
          await identity.resolve(businessId, id) != id ||
          (await _query(
            'SELECT 1 FROM local_customer_vehicles '
            'WHERE business_id=? AND vehicle_id=? AND customer_id<>? LIMIT 1',
            [businessId, id, customerId],
          )).isNotEmpty) {
        throw StateError('A vehicle is shared or has already synchronized.');
      }
      vehicleIds.add(id);
    }

    final vehicleFilter = vehicleIds.isEmpty
        ? '' : " OR vehicle_id IN (${List.filled(vehicleIds.length, '?').join(',')})";
    final relatedIds = [businessId, customerId, ...vehicleIds];
    if (vehicleIds.isNotEmpty) {
      final vehicleParameters = List.filled(vehicleIds.length, '?').join(',');
      final findings = await _query(
        'SELECT 1 FROM local_findings WHERE business_id=? '
        'AND vehicle_id IN ($vehicleParameters) LIMIT 1',
        [businessId, ...vehicleIds],
      );
      if (findings.isNotEmpty) {
        throw StateError('A vehicle has saved findings that require separate review.');
      }
      await LocalDocumentSqlStore.ensure(_db);
      final cachePrefix = LocalDocumentDetailCache.key(businessId, '');
      final otherDocuments = await _query(
        "SELECT 1 FROM local_document_details WHERE substr(cache_key,1,length(?))=? "
        "AND CASE WHEN json_valid(payload_json) THEN "
        "json_extract(payload_json,'\$.vehicle_id') IN ($vehicleParameters) "
        "AND json_extract(payload_json,'\$.customer_id') IS NOT ? "
        "ELSE 0 END LIMIT 1",
        [cachePrefix, cachePrefix, ...vehicleIds, customerId],
      );
      if (otherDocuments.isNotEmpty) {
        throw StateError('A vehicle is linked to another customer document.');
      }
    }
    final jobs = await _query(
      'SELECT * FROM local_jobs WHERE business_id=? AND (customer_id=?$vehicleFilter) ORDER BY id',
      relatedIds,
    );
    final documents = await _query(
      'SELECT * FROM local_documents WHERE business_id=? AND customer_id=? ORDER BY id',
      [businessId, customerId],
    );
    if (documents.any((row) =>
        !row.read<String>('id').startsWith('local-estimate-') ||
        row.data['kind'] != 'estimate' ||
        row.data['status'] != 'draft' ||
        row.data['sync_state'] != 'pending' ||
        row.data['converted'] != 0 ||
        row.data['job_id'] != null)) {
      throw StateError('Linked invoices or synchronized estimates require customer deletion with history.');
    }
    final estimateVehicles = <String>{};
    final draftDetails = <Map<String, dynamic>>[];
    for (final document in documents) {
      final id = document.read<String>('id');
      final detail = await LocalDocumentDetailCache(database: _db).load(businessId, id);
      if (detail == null || detail['_server_document_id'] != null ||
          detail['converted'] == true || detail['customer_id'] != customerId ||
          detail['job_id'] != null || detail['converted_invoice_id'] != null) {
        throw StateError('A draft estimate has incomplete or linked history.');
      }
      final vehicleId = detail['vehicle_id'];
      if (vehicleId is String && vehicleIds.contains(vehicleId)) {
        estimateVehicles.add(vehicleId);
      }
      draftDetails.add(detail);
    }

    // Reuse the Owner job inventory and commit path for simple unsent jobs.
    // Jobs with service, attachment, or financial history need their own
    // explicit review, since a new customer may have linked older records.
    final jobPlans = <String, List<Map<String, dynamic>>>{};
    final jobDates = <String, String?>{};
    final jobDelete = LocalJobGraphDelete.ownerDirected(_db, ownerGrant: _grant);
    final workDates = LocalJobWorkDate(_db);
    for (final job in jobs) {
      final id = job.read<String>('id');
      if (job.data['customer_id'] != customerId ||
          job.data['sync_state'] != 'pending' ||
          job.data['server_updated_at'] != null ||
          job.data['status'] != 'open' ||
          job.data['payment_state'] != null) {
        throw StateError('A linked job already has service, payment, or sync history.');
      }
      final plan = await jobDelete.preview(
        businessId: businessId, jobId: id, actorId: _grant.actorId,
      );
      if (plan.any((row) => !const {'job', 'queued_operation'}.contains(row['kind']))) {
        throw StateError('A linked job has records that require separate review.');
      }
      jobPlans[id] = plan;
      jobDates[id] = (await workDates.read(businessId, id))?.toIso8601String();
    }

    final appointments = await _query(
      'SELECT * FROM local_appointments WHERE business_id=? AND (customer_id=?$vehicleFilter) ORDER BY id',
      relatedIds,
    );
    final expected = <String, String>{
      customerId: 'customer_create',
      for (final id in vehicleIds) id: 'vehicle_create',
      for (final id in jobPlans.keys) id: 'job_create',
      for (final row in documents) row.read<String>('id'): 'document_draft_create',
    };
    for (final appointment in appointments) {
      final id = appointment.read<String>('id');
      if (!id.startsWith('local-appointment-') ||
          appointment.data['customer_id'] != customerId ||
          appointment.data['sync_state'] != 'pending' ||
          appointment.data['job_id'] != null) {
        throw StateError('An appointment is shared, linked to a job, or already synchronized.');
      }
      expected[id] = 'appointment_create';
    }

    await SyncReplayFence(_db).ensureSchema();
    final queue = await _query(
      'SELECT q.* FROM sync_outbox q WHERE q.business_id=? ORDER BY q.id',
      [businessId],
    );
    final receiptsInstalled = (await _query(
      "SELECT 1 FROM sqlite_master WHERE type='table' AND name='local_job_recovery_receipts'",
      const [],
    )).isNotEmpty;
    final related = <QueryRow>[];
    final ids = expected.keys.toSet();
    final found = <String>{};
    for (final row in queue) {
      final id = row.read<String>('entity_id');
      final payload = jsonDecode(row.read<String>('payload_json'));
      if (!expected.containsKey(id) && !_references(payload, ids)) continue;
      final queueId = row.read<int>('id');
      final fences = await _query(
        'SELECT 1 FROM sync_replay_fences_v1 WHERE business_id=? AND replay_key=? LIMIT 1',
        [businessId, 'outbox:$queueId'],
      );
      final hasReceipt = receiptsInstalled && (await _db.customSelect(
        'SELECT 1 FROM local_job_recovery_receipts WHERE business_id=? AND outbox_id=? LIMIT 1',
        variables: [Variable(businessId), Variable(queueId)],
      ).get()).isNotEmpty;
      final operation = switch (expected[id]) {
        'vehicle_create' => 'update',
        'document_draft_create' => 'create_estimate',
        _ => 'create',
      };
      if (expected[id] != row.data['entity_type'] || !found.add(id) ||
          payload is! Map || (id != customerId && payload['customer_id'] != customerId) ||
          row.data['operation'] != operation || row.data['state'] != 'pending' ||
          row.data['attempt_count'] != 0 || row.data['last_attempt_at'] != null ||
          fences.isNotEmpty || hasReceipt) {
        throw StateError('A linked operation has been edited, sent, or needs sync review.');
      }
      related.add(row);
    }
    if (found.length != expected.length) {
      throw StateError('A linked record no longer has an unsent creation.');
    }
    _grant.assertValid(businessId, _grant.actorId);
    return LocalCustomerDeletePreview._(
      customerId, vehicles, appointments, documents, estimateVehicles,
      jobs, jobPlans, related,
      jsonEncode([
        for (final rows in [customers, vehicles, appointments, documents, jobs, related])
          rows.map((row) => row.data).toList(),
        draftDetails,
        jobPlans,
        jobDates,
      ]),
    );
  }

  bool _references(Object? value, Set<String> ids) => switch (value) {
    String value => ids.contains(value),
    List values => values.any((value) => _references(value, ids)),
    Map values => values.values.any((value) => _references(value, ids)),
    _ => false,
  };
}
