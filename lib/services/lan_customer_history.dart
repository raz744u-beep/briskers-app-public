import 'package:drift/drift.dart';

import '../local/briskers_local_database.dart';
import 'customer_detail_cache.dart';
import 'lan_record_inventory.dart';
import 'local_document_detail_cache.dart';
import 'local_document_sql_store.dart';

/// The source's saved relationships, including records that the copy protocol
/// may have to hold for review. Identities match the encrypted LAN inventory.
class LanCustomerHistory {
  const LanCustomerHistory(this.db);

  final BriskersLocalDatabase db;

  Future<Map<String, Object>> share(
    String business, {
    bool includeMedia = true,
  }) async {
    final customers = await (db.select(
      db.localCustomers,
    )..where((row) => row.businessId.equals(business))).get();
    final members = <String, Set<String>>{};
    final review = <String, Set<String>>{};
    final owners = <String, Set<String>>{};
    final jobOwners = <String, Set<String>>{};
    final findingHistory = <String, List<Map<String, dynamic>>>{};
    final inspectionHistory = <String, List<Map<String, dynamic>>>{};
    String identity(String kind, String id) =>
        LanRecordInventory.recordIdentity(business, kind, id);

    for (final customer in customers) {
      members[customer.id] = {identity('customer', customer.id)};
    }
    void addFor(Iterable<String> ids, String kind, String id) {
      for (final customer in ids) {
        members[customer]?.add(identity(kind, id));
      }
    }

    void holdFor(Iterable<String> ids, String reason) {
      for (final customer in ids) {
        if (members.containsKey(customer)) {
          (review[customer] ??= {}).add(reason);
        }
      }
    }

    final links = await (db.select(
      db.localCustomerVehicles,
    )..where((row) => row.businessId.equals(business))).get();
    for (final link in links) {
      (owners[link.vehicleId] ??= {}).add(link.customerId);
      addFor([link.customerId], 'vehicle', link.vehicleId);
    }
    for (final ownersOfVehicle in owners.values.where(
      (ids) => ids.length > 1,
    )) {
      holdFor(ownersOfVehicle, 'Shared vehicle ownership needs review.');
    }

    final jobs = await (db.select(
      db.localJobs,
    )..where((row) => row.businessId.equals(business))).get();
    for (final job in jobs) {
      final ids = {
        if (job.customerId case final String id) id,
        ...?owners[job.vehicleId],
      };
      jobOwners[job.id] = ids;
      addFor(ids, 'job', job.id);
      if (ids.length > 1) {
        holdFor(ids, 'A job and its vehicle have different customer links.');
      }
    }

    await LocalDocumentSqlStore.ensure(db);
    final detailVehicles = {
      for (final row
          in await db
              .customSelect(
                "SELECT d.id, CASE WHEN json_valid(c.payload_json) THEN "
                "json_extract(c.payload_json,'\$.vehicle_id') END AS vehicle_id "
                "FROM local_documents d JOIN local_document_details c ON c.cache_key=? || d.id "
                "WHERE d.business_id=?",
                variables: [
                  Variable(LocalDocumentDetailCache.key(business, '')),
                  Variable(business),
                ],
              )
              .get())
        if (row.data['vehicle_id'] case final String vehicle)
          row.read<String>('id'): vehicle,
    };

    final documents = await (db.select(
      db.localDocuments,
    )..where((row) => row.businessId.equals(business))).get();
    for (final document in documents) {
      final ids = {
        if (document.customerId case final String id) id,
        ...?jobOwners[document.jobId],
        ...?owners[detailVehicles[document.id]],
      };
      if (const {'estimate', 'invoice'}.contains(document.kind)) {
        addFor(ids, document.kind, document.id);
        if (ids.length > 1) {
          holdFor(ids, 'A document and its job have different customer links.');
        }
      } else {
        holdFor(ids, 'A linked document type needs review.');
      }
    }

    if (includeMedia) {
      final tableNames = {
        for (final row
            in await db
                .customSelect(
                  "SELECT name FROM sqlite_master WHERE type='table'",
                )
                .get())
          row.read<String>('name'),
      };
      for (final table in const [
        'regular_payroll_tasks',
        'regular_payroll_shop_task_jobs',
      ]) {
        if (!tableNames.contains(table)) continue;
        for (final row
            in await db
                .customSelect(
                  'SELECT DISTINCT job_id FROM $table WHERE business_id=?',
                  variables: [Variable(business)],
                )
                .get()) {
          holdFor(
            jobOwners[row.data['job_id']] ?? const [],
            'Linked task and payroll history needs review.',
          );
        }
      }
      final pending = {
        for (final row
            in await db
                .customSelect(
                  "SELECT entity_id FROM sync_outbox WHERE business_id=? AND state<>'done'",
                  variables: [Variable(business)],
                )
                .get())
          row.read<String>('entity_id'),
      };
      final appointments = await (db.select(
        db.localAppointments,
      )..where((row) => row.businessId.equals(business))).get();
      for (final row in appointments) {
        holdFor({
          row.customerId,
          ...?owners[row.vehicleId],
          ...?jobOwners[row.jobId],
        }, 'Linked appointment history needs review.');
      }
      final findingPhotos = <String, List<Map<String, dynamic>>>{};
      for (final photo in await (db.select(
        db.localFindingPhotos,
      )..where((row) => row.businessId.equals(business))).get()) {
        (findingPhotos[photo.findingId] ??= []).add({
          ...photo.toJson(),
          'localFilePath': null,
        });
      }
      final inspectionPhotos = <String, List<Map<String, dynamic>>>{};
      for (final photo in await (db.select(
        db.localPreInspectionPhotos,
      )..where((row) => row.businessId.equals(business))).get()) {
        (inspectionPhotos[photo.inspectionId] ??= []).add({
          ...photo.toJson(),
          'localFilePath': null,
        });
      }
      final findings = await (db.select(
        db.localFindings,
      )..where((row) => row.businessId.equals(business))).get();
      for (final row in findings) {
        final ids = {
          ...?owners[row.vehicleId],
          ...?jobOwners[row.foundJobId],
          ...?jobOwners[row.repairJobId],
        };
        if (ids.length != 1 ||
            row.foundJobId == null ||
            row.vehicleId == null) {
          holdFor(
            ids,
            'A finding has an incomplete or conflicting customer link.',
          );
          continue;
        }
        final photos = findingPhotos[row.id] ?? const <Map<String, dynamic>>[];
        if (pending.contains(row.id) ||
            photos.any(
              (photo) =>
                  pending.contains(photo['id']) ||
                  pending.contains(photo['attachmentId']),
            )) {
          holdFor(ids, 'A linked finding or photo has a pending change.');
        }
        (findingHistory[ids.single] ??= []).add({
          'record': row.toJson(),
          'photos': photos,
        });
      }
      final inspections = await (db.select(
        db.localPreInspections,
      )..where((row) => row.businessId.equals(business))).get();
      for (final row in inspections) {
        final ids = {...?owners[row.vehicleId], ...?jobOwners[row.jobId]};
        if (ids.length != 1) {
          holdFor(
            ids,
            'An inspection has an incomplete or conflicting customer link.',
          );
          continue;
        }
        final photos =
            inspectionPhotos[row.id] ?? const <Map<String, dynamic>>[];
        if (pending.contains(row.id) ||
            photos.any(
              (photo) =>
                  pending.contains(photo['id']) ||
                  pending.contains(photo['attachmentId']),
            )) {
          holdFor(ids, 'A linked inspection or photo has a pending change.');
        }
        (inspectionHistory[ids.single] ??= []).add({
          'record': row.toJson(),
          'photos': photos,
        });
      }

      // Older devices may have findings saved only in their customer cache.
      const cache = CustomerDetailCache();
      for (final row in customers) {
        final notes = await cache.load(business, row.id, 'notes');
        if (notes is List && notes.isNotEmpty) {
          holdFor([row.id], 'Saved customer notes or attachments need review.');
        }
        final cachedFindings = await cache.load(business, row.id, 'findings');
        if (cachedFindings is! List || cachedFindings.isEmpty) continue;
        final saved = {
          for (final item
              in findingHistory[row.id] ?? const <Map<String, dynamic>>[])
            (item['record'] as Map)['id']: item,
        };
        if (cachedFindings.any(
          (item) =>
              item is! Map || !_matchesFindingCache(item, saved[item['id']]),
        )) {
          holdFor([row.id], 'Saved customer findings or photos need review.');
        }
      }
    }

    return {
      for (final row in customers)
        identity('customer', row.id): {
          'name': row.displayName,
          'members': members[row.id]!.toList(),
          'review': (review[row.id] ?? const <String>{}).toList(),
          'findings': findingHistory[row.id] ?? const [],
          'inspections': inspectionHistory[row.id] ?? const [],
        },
    };
  }

  static bool _matchesFindingCache(Map cached, Map<String, dynamic>? snapshot) {
    if (snapshot == null) return false;
    final saved = snapshot['record'] as Map;
    if (cached['body'] != saved['body'] ||
        cached['status'] != saved['status'] ||
        cached['row_version'] != saved['rowVersion'] ||
        cached['include_on_invoice'] != saved['includeOnInvoice'] ||
        cached['found_job_id'] != saved['foundJobId'] ||
        cached['repair_job_id'] != saved['repairJobId']) {
      return false;
    }
    final photos = snapshot['photos'] as List;
    final attachments = cached['attachments'];
    if (attachments == null) return photos.isEmpty;
    if (attachments is! List || attachments.length != photos.length) {
      return false;
    }
    return attachments.every(
      (attachment) =>
          attachment is Map &&
          photos.any(
            (photo) =>
                photo['attachmentId'] == attachment['attachment_id'] &&
                photo['storageBucket'] == attachment['bucket'] &&
                photo['storageKey'] == attachment['key'],
          ),
    );
  }
}
