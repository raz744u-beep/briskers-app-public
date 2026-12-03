import 'local_job_work_state.dart';

import 'dart:convert';

import 'package:drift/drift.dart' show Variable;

import '../local/briskers_local_database.dart';

/// A read/refresh is not an Owner edit. Pending or conflicted local core
/// corrections remain authoritative until their own outbox operation settles.
class LocalJobCoreProjection {
  static Future<Map<String, dynamic>> forDetail(
    BriskersLocalDatabase db,
    String business,
    Map<String, dynamic> remote,
  ) async {
    final job = await merge(db, business, remote);
    final vin = job['vehicle_vin']?.toString().trim() ?? '';
    final vehicleId = job['vehicle_id']?.toString().trim() ?? '';
    if (vin.isNotEmpty || vehicleId.isEmpty) return job;

    final vehicle = await db.customSelect(
      "SELECT NULLIF(TRIM(vin), '') AS vin FROM local_vehicles "
      'WHERE business_id=? AND id=?',
      variables: [Variable(business), Variable(vehicleId)],
    ).getSingleOrNull();
    final linkedVin = vehicle?.readNullable<String>('vin');
    return linkedVin == null ? job : {...job, 'vehicle_vin': linkedVin};
  }

  static Future<Map<String, dynamic>> merge(
    BriskersLocalDatabase db,
    String business,
    Map<String, dynamic> remote,
  ) async {
    final id = remote['id']?.toString() ?? '';
    final pending = await db
        .customSelect(
          "SELECT payload_json FROM sync_outbox WHERE business_id=? AND entity_id=? "
          "AND entity_type='job_admin' AND state IN ('pending','conflict','inflight')",
          variables: [Variable(business), Variable(id)],
        )
        .get();
    final corePending = pending.any((row) {
      try {
        final payload = jsonDecode(row.read<String>('payload_json'));
        return payload is Map && payload['core_changed'] == true;
      } catch (_) {
        return false;
      }
    });
    final statusPending = pending.any((row) {
      try {
        final payload = jsonDecode(row.read<String>('payload_json'));
        return payload is Map && payload['status_changed'] == true;
      } catch (_) {
        return false;
      }
    });
    final local = await db
        .customSelect(
          'SELECT * FROM local_jobs WHERE business_id=? AND id=?',
          variables: [Variable(business), Variable(id)],
        )
        .getSingleOrNull();
    if (local == null) return remote;
    final projected = await LocalJobWorkState(db)
        .projectStatus(business, remote, local.data, pending: statusPending);
    if (!corePending) return projected;
    return {
      ...projected,
      for (final key in [
        'customer_id',
        'customer_name',
        'vehicle_id',
        'vehicle_vin',
        'vehicle_plate',
        'title',
        'requested_work',
        'planned_hours',
      ])
        key: local.data[key],
      'vehicle': local.data['vehicle_label'],
      '_local_core_pending': true,
    };
  }
}
