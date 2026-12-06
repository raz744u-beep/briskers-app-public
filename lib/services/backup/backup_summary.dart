import 'incremental_backup.dart';

/// Logical restore totals count the database once. Transfer totals count its
/// actual payload, which can be a small set of changed blocks.
Map<String, Object?> summarizeBackup(
  Map<String, dynamic> manifest, {
  Map<Object?, Object?>? baseline,
  Map<String, Map<String, int>>? recordChanges,
}) {
  final files = (manifest['files'] as Map).cast<String, Map>();
  final reused = manifest['stored_files'] as Map? ?? const {};
  final splitDatabase = manifest.containsKey('database_parts');
  final logical = files.keys.where(
    (path) => !path.startsWith('DatabasePages/'),
  );
  final written = files.keys.where(
    (path) =>
        !reused.containsKey(path) &&
        !(splitDatabase && path == IncrementalBackup.databasePath),
  );

  int bytes(Iterable<String> paths) =>
      paths.fold(0, (sum, path) => sum + (files[path]!['bytes'] as int));

  final photos = RegExp(
    r'\.(jpg|jpeg|png|webp|heic|heif|gif|bmp|tiff?|avif|img)$',
    caseSensitive: false,
  );
  bool isPicture(String path) => photos.hasMatch(path);

  return {
    if (baseline != null) ...{
      'previous_at': baseline['previousCreatedAt'],
      'previous_files': baseline['previousFiles'],
      'previous_bytes': baseline['previousBytes'],
    },
    'current_files': logical.length,
    'current_bytes': bytes(logical),
    'written_files': written.length,
    'written_bytes': bytes(written),
    'photos_copied': written.where(isPicture).length,
    'photos_reused': logical
        .where((path) => reused.containsKey(path) && isPicture(path))
        .length,
    'record_changes': recordChanges,
  };
}
