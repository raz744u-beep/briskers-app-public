import 'dart:convert';
import 'dart:io';

import 'backup_archive.dart';

/// Keeps a complete SQLite snapshot and reuses other unchanged backup files.
class IncrementalBackup {
  IncrementalBackup(Map<Object?, Object?> index)
    : _index = index.cast<String, String>();

  static const format = 2;
  static const databasePath = 'Database/briskers_local.sqlite';

  final Map<String, String> _index;
  final reusedFiles = <String, Map<String, Object>>{};
  final storedFiles = <String, String>{};

  Future<bool> reuse(String path, File file) async {
    final before = await file.stat();
    final digest = await BackupArchive.digest(file);
    final after = await file.stat();
    if (before.size != after.size || before.modified != after.modified) {
      return false;
    }
    return _reuseMetadata(path, {'bytes': after.size, 'sha256': digest});
  }

  bool _reuseMetadata(String path, Map<String, Object> metadata) {
    final storedPath = _index['${metadata['bytes']}:${metadata['sha256']}'];
    if (storedPath == null) return false;
    reusedFiles[path] = metadata;
    storedFiles[path] = storedPath;
    return true;
  }

  Future<void> prepare(Directory folder, Map<String, dynamic> manifest) async {
    final files = (manifest['files'] as Map).cast<String, Map>();
    for (final path in ['Settings/preferences.json', 'App/Briskers.apk']) {
      final metadata = files[path];
      if (metadata != null && _reuseMetadata(path, metadata.cast())) {
        await File('${folder.path}/$path').delete();
      }
    }
    files.addAll(reusedFiles);
    manifest['format'] = format;
    manifest['stored_files'] = storedFiles;
    await File(
      '${folder.path}/${BackupArchive.manifestName}',
    ).writeAsString(jsonEncode(manifest), flush: true);
  }
}
