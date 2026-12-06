import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';

import 'backup_archive.dart';

/// Prepares a dated index of the whole snapshot and stages only new payloads.
class IncrementalBackup {
  IncrementalBackup(Map<Object?, Object?> index)
    : _index = index.cast<String, String>();

  static const format = 2;
  static const databasePath = 'Database/briskers_local.sqlite';
  static const _blockSize = 1024 * 1024;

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
    final database = File('${folder.path}/$databasePath');
    final files = (manifest['files'] as Map).cast<String, Map>();
    if (!_reuseMetadata(databasePath, files[databasePath]!.cast())) {
      manifest['database_parts'] = await _splitDatabase(
        folder,
        database,
        files,
      );
    }
    await database.delete();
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

  Future<List<String>> _splitDatabase(
    Directory folder,
    File database,
    Map<String, Map> files,
  ) async {
    final parts = <String>[];
    await Directory('${folder.path}/DatabasePages').create();
    final input = await database.open();
    try {
      while (true) {
        final data = await input.read(_blockSize);
        if (data.isEmpty) break;
        final block = await Sha256().hash(data);
        final path =
            'DatabasePages/part-${parts.length.toString().padLeft(8, '0')}.bin';
        final metadata = {
          'bytes': data.length,
          'sha256': block.bytes
              .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
              .join(),
        };
        if (!_reuseMetadata(path, metadata)) {
          await File('${folder.path}/$path').writeAsBytes(data);
          files[path] = metadata;
        }
        parts.add(path);
      }
    } finally {
      await input.close();
    }
    return parts;
  }
}
