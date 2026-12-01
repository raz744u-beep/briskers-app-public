import 'dart:convert';
import 'dart:io';

import 'package:cryptography/dart.dart';
import 'package:drift/drift.dart';
import 'package:path_provider/path_provider.dart';

import '../local/briskers_local_database.dart';
import 'local_attachment_cache.dart';
import 'local_financial_cache.dart' as financial;
import 'local_job_deletion_v3.dart';
import 'local_job_quarantine.dart';
import 'local_job_retirement.dart';

/// Copies files for existing, synchronized job photos and expense receipts.
class LanJobPhotoCopy {
  LanJobPhotoCopy(
    this.db, {
    Future<Directory> Function()? directory,
    LocalAttachmentCache? cache,
  }) : directory = directory ?? getApplicationSupportDirectory,
       _cache = cache ?? LocalAttachmentCache();

  final BriskersLocalDatabase db;
  final LocalAttachmentCache _cache;
  final Future<Directory> Function() directory;
  static const maxBytes = 8 * 1024 * 1024;

  Future<Map<String, QueryRow>> _photos(
    String business, {
    QueryRow? only,
  }) async {
    final kind = only?.data['kind'];
    final id = only?.read<String>('id');
    final blocked = {
      ...await LocalJobRetirement.blockedJobIds(db, business),
      ...await LocalJobDeletionV3.blockedIds(db, business),
      ...await LocalJobQuarantine.blockedJobIds(db, business),
      ...await LocalJobQuarantine.blockedEntityIds(db, business),
    };
    final rows = kind != null
        ? <QueryRow>[]
        : await db
              .customSelect(
                '''
      SELECT p.id, p.inspection_id, p.attachment_id, i.job_id, j.vehicle_id,
             p.storage_bucket, p.storage_key, p.byte_size, p.local_file_path
      FROM local_pre_inspection_photos p
      JOIN local_pre_inspections i ON i.id=p.inspection_id AND i.business_id=p.business_id
      JOIN local_jobs j ON j.id=i.job_id AND j.business_id=i.business_id
      WHERE p.business_id=? AND p.upload_state='synced' AND i.sync_state='synced'
        AND j.sync_state='synced' AND j.access_scope='full'
        AND p.byte_size BETWEEN 1 AND ?
        AND p.storage_bucket<>'' AND p.storage_key<>''
        AND (? IS NULL OR p.id=?)
      ORDER BY p.id
    ''',
                variables: [
                  Variable(business),
                  const Variable(maxBytes),
                  Variable(id),
                  Variable(id),
                ],
              )
              .get();
    final findings = only != null && kind != 'finding'
        ? <QueryRow>[]
        : await db
              .customSelect(
                '''
      SELECT 'finding' AS kind, p.id, p.finding_id, p.attachment_id,
             f.found_job_id AS job_id, f.repair_job_id, f.vehicle_id,
             p.storage_bucket, p.storage_key, p.byte_size, p.local_file_path
      FROM local_finding_photos p
      JOIN local_findings f ON f.id=p.finding_id AND f.business_id=p.business_id
      JOIN local_jobs j ON j.id=f.found_job_id AND j.business_id=f.business_id
        AND j.vehicle_id=f.vehicle_id
      WHERE p.business_id=? AND p.upload_state='synced' AND f.sync_state='synced'
        AND j.sync_state='synced' AND j.access_scope='full'
        AND p.byte_size BETWEEN 1 AND ?
        AND p.storage_bucket<>'' AND p.storage_key<>''
        AND (? IS NULL OR p.id=?)
      ORDER BY p.id
    ''',
                variables: [
                  Variable(business),
                  const Variable(maxBytes),
                  Variable(id),
                  Variable(id),
                ],
              )
              .get();
    final receipts = only == null || kind == 'receipt'
        ? await _receipts(business, cacheKey: only?.read<String>('cache_key'))
        : <QueryRow>[];
    return {
      for (final row in [...rows, ...findings, ...receipts])
        if (![
          'id',
          'inspection_id',
          'finding_id',
          'repair_job_id',
          'attachment_id',
          'job_id',
        ].any((column) => blocked.contains(row.data[column])))
          _key(business, row): row,
    };
  }

  Future<List<QueryRow>> _receipts(String business, {String? cacheKey}) async {
    const prefix = 'transaction_detail_';
    final hasDeletions = await db
        .customSelect(
          "SELECT 1 FROM sqlite_master WHERE name='local_financial_deletions' AND type='table'",
        )
        .getSingleOrNull();
    final rows = await db
        .customSelect(
          "SELECT cache_key,payload_json FROM local_financial_cache c "
          "WHERE business_id=? AND cache_key GLOB 'transaction_detail_*' "
          "${cacheKey == null ? '' : 'AND cache_key=? '}"
          "AND NOT EXISTS (SELECT 1 FROM sync_outbox o WHERE o.business_id=c.business_id "
          "AND o.entity_id=substr(c.cache_key,${prefix.length + 1}) AND o.state<>'done') "
          "${hasDeletions == null ? '' : 'AND NOT EXISTS (SELECT 1 FROM local_financial_deletions d '
                    'WHERE d.business_id=c.business_id AND d.transaction_id=substr(c.cache_key,${prefix.length + 1}))'}",
          variables: [
            Variable(business),
            if (cacheKey != null) Variable(cacheKey),
          ],
        )
        .get();
    final receipts = <QueryRow>[];
    for (final row in rows) {
      final cacheKey = row.read<String>('cache_key');
      final transactionId = cacheKey.substring(prefix.length);
      if (transactionId.isEmpty || transactionId.startsWith('local-')) continue;
      Object? detail;
      try {
        detail = jsonDecode(row.read<String>('payload_json'));
      } on FormatException {
        continue;
      }
      if (detail is! Map<String, dynamic> ||
          !financial.LocalFinancialCache.matchesTransaction(
            detail,
            business,
            transactionId,
          ) ||
          detail['id'] != transactionId ||
          detail['direction'] != 'expense' ||
          !const {null, 'synced'}.contains(detail['sync_state']) ||
          detail['attachments'] is! List) {
        continue;
      }
      for (final (index, raw) in (detail['attachments'] as List).indexed) {
        if (raw is! Map) continue;
        final id = raw['attachment_id'] ?? raw['id'];
        final bucket = raw['bucket'];
        final key = raw['key'];
        final size = raw['byte_size'];
        final localPath = raw['local_file_path'];
        if (id is! String ||
            id.isEmpty ||
            id.startsWith('local-') ||
            bucket is! String ||
            bucket.isEmpty ||
            key is! String ||
            key.isEmpty ||
            size is! int ||
            size < 1 ||
            size > maxBytes ||
            !const {null, 'synced'}.contains(raw['upload_state'])) {
          continue;
        }
        receipts.add(
          QueryRow({
            'kind': 'receipt',
            'id': transactionId,
            'attachment_id': id,
            'storage_bucket': bucket,
            'storage_key': key,
            'byte_size': size,
            'cache_key': cacheKey,
            'attachment_index': index,
            'local_file_path': localPath is String ? localPath : null,
          }, db),
        );
      }
    }
    return receipts;
  }

  static String _key(String business, QueryRow row) => base64UrlEncode(
    const DartSha256()
        .hashSync(
          utf8.encode(
            jsonEncode([
              business,
              for (final entry in row.data.entries)
                if (entry.key != 'local_file_path') entry.value,
            ]),
          ),
        )
        .bytes,
  );

  Future<Map<String, File>> offer(String business) async {
    final support = await directory();
    final root = await support.resolveSymbolicLinks();
    final photos = await _photos(business);
    final files = <String, File>{};
    for (final entry in photos.entries) {
      final row = entry.value;
      final name = row.readNullable<String>('local_file_path');
      File? file;
      if (name != null &&
          name.startsWith('${support.path}${Platform.pathSeparator}')) {
        file = await _shareable(File(name), root, row);
      }
      if (file == null) {
        final cached = await _cache.existing(
          row.read<String>('storage_bucket'),
          row.read<String>('storage_key'),
        );
        if (cached != null) file = await _shareable(cached, root, row);
      }
      if (file != null) files[entry.key] = file;
    }
    return files;
  }

  Future<File?> _shareable(File candidate, String root, QueryRow row) async {
    try {
      final file = File(await candidate.resolveSymbolicLinks());
      if (file.path.startsWith('$root${Platform.pathSeparator}') &&
          await file.length() == row.read<int>('byte_size')) {
        return file;
      }
    } on FileSystemException {
      return null;
    }
    return null;
  }

  Future<int> copyCustomerPhotos(
    String business,
    Set<(String, String)> requiredPhotos,
    Future<List<int>> Function(String key) fetch,
    List<Directory> staged,
  ) async {
    final rows = await _photos(business);
    final keys = {
      for (final entry in rows.entries)
        if (requiredPhotos.contains((
              entry.value.data['kind'] == 'finding' ? 'finding' : 'inspection',
              entry.value.read<String>('id'),
            )) &&
            entry.value.data['kind'] != 'receipt')
          entry.key,
    };
    if (keys.length != requiredPhotos.length) {
      throw StateError('A linked photo is unavailable for customer copy.');
    }
    return copyMissing(business, keys, fetch, staged: staged);
  }

  Future<int> copyMissing(
    String business,
    Set<String> offered,
    Future<List<int>> Function(String key) fetch, {
    List<Directory>? staged,
  }) async {
    final photos = await _photos(business);
    final root = await directory();
    var copied = 0;
    for (final key in offered.intersection(photos.keys.toSet())) {
      final candidate = photos[key]!;
      final existing = candidate.readNullable<String>('local_file_path');
      if (existing != null &&
          existing.isNotEmpty &&
          await File(existing).exists()) {
        if (staged != null &&
            await File(existing).length() != candidate.read<int>('byte_size')) {
          throw StateError('A saved customer photo needs review.');
        }
        continue;
      }
      final bytes = await fetch(key);
      if (bytes.length != candidate.read<int>('byte_size')) {
        throw const FormatException('The received photo is incomplete.');
      }
      final media = await Directory(
        '${root.path}/briskers_media',
      ).create(recursive: true);
      final folder = await media.createTemp('lan-job-photo-');
      var saved = false;
      try {
        final file = await File(
          '${folder.path}/photo',
        ).writeAsBytes(bytes, flush: true);
        saved = await db.transaction(() async {
          final current = (await _photos(business, only: candidate))[key];
          if (current == null) return false;
          final previous = current.readNullable<String>('local_file_path');
          if (previous != null &&
              previous.isNotEmpty &&
              await File(previous).exists()) {
            return false;
          }
          final id = current.read<String>('id');
          if (current.data['kind'] == 'receipt') {
            final index = current.read<int>('attachment_index');
            await db.customStatement(
              'UPDATE local_financial_cache SET payload_json=json_set(payload_json,?,?) '
              'WHERE business_id=? AND cache_key=?',
              [
                '\$.attachments[$index].local_file_path',
                file.path,
                business,
                current.read<String>('cache_key'),
              ],
            );
          } else if (current.data['kind'] == 'finding') {
            await (db.update(db.localFindingPhotos)..where(
                  (row) => row.businessId.equals(business) & row.id.equals(id),
                ))
                .write(
                  LocalFindingPhotosCompanion(localFilePath: Value(file.path)),
                );
          } else {
            await (db.update(db.localPreInspectionPhotos)..where(
                  (row) => row.businessId.equals(business) & row.id.equals(id),
                ))
                .write(
                  LocalPreInspectionPhotosCompanion(
                    localFilePath: Value(file.path),
                  ),
                );
          }
          return true;
        });
        if (saved) {
          staged?.add(folder);
          copied++;
        } else if (staged != null) {
          throw StateError('A linked photo could not be saved.');
        }
      } finally {
        if (!saved) await folder.delete(recursive: true);
      }
    }
    return copied;
  }
}
