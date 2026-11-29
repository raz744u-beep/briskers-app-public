import 'dart:io';

import 'package:drift/drift.dart';

import '../local/briskers_local_database.dart';
import 'lan_job_photo_copy.dart';
import 'lan_record_inventory.dart';
import 'local_job_deletion_v3.dart';
import 'local_job_quarantine.dart';

/// Applies inspection and finding rows inside the enclosing customer's
/// transaction. New file folders are returned to its rollback cleanup.
class LanCustomerInspectionCopy {
  const LanCustomerInspectionCopy(this.db, {this.photoDirectory});

  final BriskersLocalDatabase db;
  final Future<Directory> Function()? photoDirectory;

  Future<int> copy(
    String business,
    Set<String> members,
    List<Map<String, dynamic>> findings,
    List<Map<String, dynamic>> inspections,
    Future<List<int>> Function(String key)? fetchPhoto,
    List<Directory> staged,
  ) async {
    if (findings.isEmpty && inspections.isEmpty) return 0;
    final blocked = {
      ...await LocalJobDeletionV3.blockedIds(db, business),
      ...await LocalJobQuarantine.blockedEntityIds(db, business),
      for (final row
          in await db
              .customSelect(
                "SELECT entity_id FROM sync_outbox WHERE business_id=? AND state<>'done'",
                variables: [Variable(business)],
              )
              .get())
        row.read<String>('entity_id'),
    };
    final photos = <(String, String)>{};
    final seen = <(String, String)>{};
    int copied = 0;

    bool linked(String kind, String? id) =>
        id != null &&
        members.contains(LanRecordInventory.recordIdentity(business, kind, id));
    void validate(String kind, String id, String shop, String state) {
      if (shop != business ||
          state != 'synced' ||
          id.isEmpty ||
          id.startsWith('local-') ||
          blocked.contains(id) ||
          !seen.add((kind, id))) {
        throw StateError('A linked $kind needs review.');
      }
    }

    for (final entry in inspections) {
      final row = LocalPreInspection.fromJson(_record(entry));
      validate('inspection', row.id, row.businessId, row.syncState);
      if (!linked('job', row.jobId) ||
          (row.vehicleId != null && !linked('vehicle', row.vehicleId))) {
        throw StateError('A linked inspection has a missing job or vehicle.');
      }
      copied += await _save(
        row,
        (db.select(
          db.localPreInspections,
        )..where((item) => item.id.equals(row.id))).getSingleOrNull(),
        () => db.into(db.localPreInspections).insert(row),
      );
      for (final payload in _photos(entry)) {
        final photo = LocalPreInspectionPhoto.fromJson(payload);
        validate(
          'inspection photo',
          photo.id,
          photo.businessId,
          photo.uploadState,
        );
        if (photo.inspectionId != row.id ||
            photo.localFilePath != null ||
            blocked.contains(photo.attachmentId)) {
          throw StateError('A linked inspection photo needs review.');
        }
        final saved = await (db.select(
          db.localPreInspectionPhotos,
        )..where((item) => item.id.equals(photo.id))).getSingleOrNull();
        copied += await _save(
          photo,
          Future.value(saved?.copyWith(localFilePath: const Value(null))),
          () => db.into(db.localPreInspectionPhotos).insert(photo),
        );
        photos.add(('inspection', photo.id));
      }
    }

    for (final entry in findings) {
      final row = LocalFinding.fromJson(_record(entry));
      validate('finding', row.id, row.businessId, row.syncState);
      if (!linked('job', row.foundJobId) ||
          !linked('vehicle', row.vehicleId) ||
          (row.repairJobId != null && !linked('job', row.repairJobId))) {
        throw StateError('A linked finding has a missing job or vehicle.');
      }
      copied += await _save(
        row,
        (db.select(
          db.localFindings,
        )..where((item) => item.id.equals(row.id))).getSingleOrNull(),
        () => db.into(db.localFindings).insert(row),
      );
      for (final payload in _photos(entry)) {
        final photo = LocalFindingPhoto.fromJson(payload);
        validate(
          'finding photo',
          photo.id,
          photo.businessId,
          photo.uploadState,
        );
        if (photo.findingId != row.id ||
            photo.localFilePath != null ||
            blocked.contains(photo.attachmentId)) {
          throw StateError('A linked finding photo needs review.');
        }
        final saved = await (db.select(
          db.localFindingPhotos,
        )..where((item) => item.id.equals(photo.id))).getSingleOrNull();
        copied += await _save(
          photo,
          Future.value(saved?.copyWith(localFilePath: const Value(null))),
          () => db.into(db.localFindingPhotos).insert(photo),
        );
        photos.add(('finding', photo.id));
      }
    }

    if (photos.isEmpty) return copied;
    if (fetchPhoto == null) {
      throw StateError('Linked photos need a live copy session.');
    }
    return copied +
        await LanJobPhotoCopy(
          db,
          directory: photoDirectory,
        ).copyCustomerPhotos(business, photos, fetchPhoto, staged);
  }

  static Future<int> _save<T>(
    T incoming,
    Future<T?> existing,
    Future<int> Function() insert,
  ) async {
    final saved = await existing;
    if (saved == incoming) return 0;
    if (saved != null) {
      throw StateError(
        'A linked finding or inspection differs on both phones.',
      );
    }
    await insert();
    return 1;
  }

  static Map<String, dynamic> _record(Map<String, dynamic> row) =>
      (row['record'] as Map).cast<String, dynamic>();
  static Iterable<Map<String, dynamic>> _photos(Map<String, dynamic> row) =>
      (row['photos'] as List).cast<Map<String, dynamic>>();
}
