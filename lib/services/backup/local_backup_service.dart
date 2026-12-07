import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../local/local_database_provider.dart';
import '../../core/connection_mode.dart';
import '../device_owner_authorization.dart';
import '../offline_attachment_mirror_service.dart';
import 'backup_archive.dart';
import 'backup_record_changes.dart';
import 'backup_summary.dart';
import 'expenseiq_originals_import.dart';
import 'incremental_backup.dart';
import 'restored_attachment_lookup.dart';

class LocalBackupService {
  static const channel = MethodChannel('com.briskers/backup');
  static final progress = ValueNotifier<String>('');
  static final backupsSaved = ValueNotifier<int>(0);
  static final transferProgress = ValueNotifier<BackupTransferProgress?>(null);

  static void listenForTransferProgress() {
    channel.setMethodCallHandler((call) async {
      final arguments = call.arguments;
      if (call.method != 'backupProgress' || arguments is! Map) return;
      final update = BackupTransferProgress.fromNative(arguments);
      transferProgress.value = update;
      progress.value = update.description;
    });
  }

  static String failureMessage(Object error) {
    if (error is PlatformException) {
      return error.message ?? 'The transfer was interrupted. Try again.';
    }
    if (error is FileSystemException && error.osError?.errorCode == 28) {
      return 'There is not enough free space on this device to prepare the backup.';
    }
    if (error is StateError) return error.message;
    return error.toString();
  }

  static bool _busy = false;
  static bool _checkingSchedule = false;
  static const rootKey = 'briskers_backup_tree_v1';
  static const statusKey = 'briskers_backup_status_v1';
  static const _expenseIqImportStatus =
      'briskers_backup_expenseiq_import_status_v1';
  static const automaticKey = 'briskers_backup_automatic_v1';
  static const weeklyFullKey = 'briskers_backup_weekly_full_v1';
  static const businessKey = 'briskers_backup_business_v1';
  static String _lastFullKey(String business, String destination) =>
      'briskers_backup_full_at_v1:$business:$destination';
  static const restoreRequest = 'briskers_backup_restore_request_v1';
  static Future<File> _restoreRequestFile() async => File(
    '${(await getApplicationSupportDirectory()).path}/backup-restore-request.json',
  );

  static bool safePreference(String key) =>
      key.startsWith('briskers_') &&
      !RegExp(
        r'auth|token|secret|password|session|enrollment|device|backup|membership|role|supabase|gateway',
        caseSensitive: false,
      ).hasMatch(key);

  @visibleForTesting
  static Future<void> Function(String)? debugOwnerAuthorization;

  static Future<void> authorize(String businessId) async {
    Future<void> Function(String)? testAuthorization;
    assert(() {
      testAuthorization = debugOwnerAuthorization;
      return true;
    }());
    final override = testAuthorization;
    if (override != null) {
      await override(businessId);
      return;
    }
    await DeviceOwnerAuthorization.instance.authority.authorizeSession(
      businessId,
    );
  }

  static Future<String?> chooseFolder() =>
      channel.invokeMethod<String>('pickFolder');

  static Future<void> importExpenseIqOriginals(String businessId) async {
    await authorize(businessId);
    if (_busy) {
      throw StateError('A backup, restore, or photo import is already running');
    }
    _busy = true;
    Directory? scratch;
    try {
      final tree = await channel.invokeMethod<String>(
        'pickExpenseIqOriginalsFolder',
      );
      if (tree == null) return;
      final prefs = await SharedPreferences.getInstance();
      final support = await getApplicationSupportDirectory();
      scratch = await (await getTemporaryDirectory()).createTemp(
        'expenseiq-import-',
      );
      await prefs.setString(
        _expenseIqImportStatus,
        jsonEncode({'business_id': businessId, 'complete': false}),
      );
      final result = await ExpenseIqOriginalsImport(
        localDatabase,
        Directory('${support.path}/briskers_media/expenseiq_originals'),
        scratch,
        channel,
      ).run(businessId, tree, (message) => progress.value = message);
      await prefs.setString(
        _expenseIqImportStatus,
        jsonEncode({
          'business_id': businessId,
          'complete': result.unreadable == 0 && result.outstanding == 0,
          'unreadable': result.unreadable,
          'outstanding': result.outstanding,
        }),
      );
      final summary =
          '${result.scanned} photos found · ${result.copied} copied · '
          '${result.reused} already stored · ${result.unreadable} unreadable. '
          '${result.linked} receipt links updated · ${result.outstanding} still need review. '
          'Create a new backup to include these photos.';
      progress.value = summary;
    } finally {
      try {
        if (scratch != null && await scratch.exists()) {
          await scratch.delete(recursive: true);
        }
      } finally {
        _busy = false;
      }
    }
  }

  static Future<Map<String, dynamic>> create(
    String businessId, {
    bool incremental = false,
  }) async {
    await authorize(businessId);
    if (_busy) throw StateError('A backup or restore is already running');
    _busy = true;
    transferProgress.value = null;
    listenForTransferProgress();
    Directory? scratch;
    try {
      final prefs = await SharedPreferences.getInstance();
      final tree = prefs.getString(rootKey);
      if (tree == null) throw StateError('Choose a backup folder first');
      final root = await getTemporaryDirectory();
      scratch = await root.createTemp('briskers-backup-');
      final payload = Directory('${scratch.path}/payload');
      final previousPath = '${scratch.path}/previous.sqlite';
      Map<Object?, Object?>? baseline;
      if (incremental) {
        progress.value = 'Finding saved backup files';
        baseline = await channel.invokeMapMethod<Object?, Object?>(
          'incrementalIndex',
          {
            'tree': tree,
            'businessId': businessId,
            'previousDatabase': previousPath,
          },
        );
        if (baseline == null) {
          throw StateError(
            'Choose the folder containing your existing Briskers backup.',
          );
        }
      }
      final plan = baseline == null
          ? null
          : IncrementalBackup(baseline['index'] as Map<Object?, Object?>);
      progress.value = 'Database · Saving a SQLite snapshot';
      final manifest = await snapshot(businessId, payload, incremental: plan);
      Map<String, Map<String, int>>? recordChanges;
      if (baseline?['canCompareRecords'] == true) {
        progress.value = 'Comparing shop records';
        final currentPath = '${payload.path}/${IncrementalBackup.databasePath}';
        try {
          recordChanges = await Isolate.run(
            () => BackupRecordChanges.compare(
              previousPath,
              currentPath,
              businessId,
            ),
          );
        } on SqliteException {
          // A comparison failure must not prevent the new snapshot from saving.
        }
        await File(previousPath).delete();
      }
      if (plan != null) await plan.prepare(payload, manifest);
      Map<String, Object?> details() => summarizeBackup(
        manifest,
        baseline: baseline,
        recordChanges: recordChanges,
      );
      final name =
          'backup-${DateTime.now().toUtc().toIso8601String().replaceAll(':', '-')}-${DateTime.now().microsecondsSinceEpoch}';
      Future<String?> export() async {
        manifest['summary'] = details();
        await File(
          '${payload.path}/${BackupArchive.manifestName}',
        ).writeAsString(jsonEncode(manifest), flush: true);
        progress.value =
            'Copying backup to your folder and checking every file';
        return channel.invokeMethod<String>('exportFolder', {
          'tree': tree,
          'source': payload.path,
          'name': name,
        });
      }

      String? exported;
      try {
        exported = await export();
      } on PlatformException catch (error) {
        if (plan == null ||
            error.code != 'backup_reuse_unavailable' ||
            error.details is! List) {
          rethrow;
        }
        final paths = (error.details as List).cast<String>().toSet();
        if (paths.isEmpty || !paths.every(plan.storedFiles.containsKey)) {
          rethrow;
        }
        progress.value = 'Recopying ${paths.length} files from this device';
        await _replaceReusedFiles(payload, manifest, plan, paths);
        // The first export checks references before creating the dated folder.
        exported = await export();
      }
      if (exported == null) {
        throw StateError('Backup folder copy did not finish');
      }
      final status = <String, dynamic>{
        'created_at': manifest['created_at'],
        'business_id': businessId,
        'complete': manifest['complete'],
        'warnings': manifest['warnings'],
        'folder': exported,
        'files': (manifest['summary'] as Map)['current_files'],
        'summary': manifest['summary'],
        'incremental': plan != null,
        'destination': tree,
      };
      final fullKey = _lastFullKey(businessId, tree);
      if (plan == null) {
        await prefs.setString(fullKey, manifest['created_at'] as String);
      } else if (!prefs.containsKey(fullKey)) {
        final previous = prefs.getString(statusKey);
        final lastFull = _previousBackupTime(
          previous,
          tree,
          businessId,
          fullOnly: true,
        );
        if (lastFull != null) {
          await prefs.setString(fullKey, lastFull.toIso8601String());
        }
      }
      await prefs.setString(statusKey, jsonEncode(status));
      backupsSaved.value++;
      final update = transferProgress.value;
      final summary = update == null ? '' : '\n${update.byteSummary}';
      final type = plan == null ? 'Full backup' : 'Incremental backup';
      progress.value = manifest['complete'] == true
          ? '$type verified$summary'
          : '$type saved with warnings$summary';
      return status;
    } catch (error) {
      progress.value = '';
      rethrow;
    } finally {
      channel.setMethodCallHandler(null);
      transferProgress.value = null;
      try {
        if (scratch != null && await scratch.exists()) {
          await scratch.delete(recursive: true);
        }
      } on FileSystemException catch (error) {
        debugPrint('Could not remove backup staging: ${error.osError}');
      } finally {
        _busy = false;
      }
    }
  }

  static Future<void> _replaceReusedFiles(
    Directory folder,
    Map<String, dynamic> manifest,
    IncrementalBackup plan,
    Set<String> paths,
  ) async {
    final sources = (manifest['source_files'] as Map).cast<String, String>();
    final originals = <String, List<String>>{};
    for (final entry in sources.entries) {
      if (paths.contains(entry.value)) {
        originals.putIfAbsent(entry.value, () => []).add(entry.key);
      }
    }
    for (final path in paths) {
      final destination = File(
        '${folder.path}/${BackupArchive.safeRelative(path)}',
      );
      final expected = plan.reusedFiles[path]!;
      Future<bool> matches() async =>
          await destination.exists() &&
          await destination.length() == expected['bytes'] &&
          await BackupArchive.digest(destination) == expected['sha256'];
      var restored = await matches();
      for (final original in originals[path] ?? const <String>[]) {
        if (restored) break;
        await destination.parent.create(recursive: true);
        if (original.startsWith('content://')) {
          await channel.invokeMethod<void>('copyOriginal', {
            'uri': original,
            'destination': destination.path,
          });
        } else {
          final file = File(
            original.startsWith('file://')
                ? Uri.parse(original).toFilePath()
                : original,
          );
          if (!await file.exists()) continue;
          await file.copy(destination.path);
        }
        restored = await matches();
      }
      if (!restored) {
        throw StateError(
          'The original for $path could not be verified on this device.',
        );
      }
      plan.storedFiles.remove(path);
    }
  }

  static Future<Map<String, dynamic>> snapshot(
    String businessId,
    Directory folder, {
    IncrementalBackup? incremental,
  }) async {
    final dbFile = File('${folder.path}/Database/briskers_local.sqlite');
    await dbFile.parent.create(recursive: true);
    // SQLite's own snapshot includes committed WAL pages; copying a live .sqlite
    // file directly can silently omit the most recent offline records.
    await localDatabase.customStatement('VACUUM INTO ?', [dbFile.path]);
    final sourceFiles = <String, String>{};
    final warnings = <String>[];
    final localPaths = <String, String>{};
    var index = 0;
    Future<void> copyOriginal(String original) async {
      if (sourceFiles.containsKey(original)) return;
      final lower = original.toLowerCase();
      final area = lower.contains('receipt') || lower.contains('expense')
          ? 'Receipts'
          : lower.endsWith('.pdf')
          ? 'Documents'
          : RegExp(r'\.(jpg|jpeg|png|webp|heic|gif|img)$').hasMatch(lower) ||
                lower.contains('photo') ||
                lower.contains('attachment_cache')
          ? 'Photos'
          : 'Originals';
      final extension =
          RegExp(r'\.[a-zA-Z0-9]{1,8}$').firstMatch(original)?.group(0) ??
          '.bin';
      final relative = '$area/file-${index++}$extension';
      final destination = File('${folder.path}/$relative');
      await destination.parent.create(recursive: true);
      try {
        if (original.startsWith('content://')) {
          await channel.invokeMethod<void>('copyOriginal', {
            'uri': original,
            'destination': destination.path,
          });
        } else {
          final path = original.startsWith('file://')
              ? Uri.parse(original).toFilePath()
              : original;
          final alreadyCopied = localPaths[path];
          if (alreadyCopied != null) {
            sourceFiles[original] = alreadyCopied;
            return;
          }
          final type = await FileSystemEntity.type(path, followLinks: false);
          if (type == FileSystemEntityType.directory) return;
          if (type != FileSystemEntityType.file) {
            throw StateError('Original unavailable');
          }
          final file = File(path);
          if (await file.length() == 0) {
            throw StateError('Original is empty');
          }
          if (incremental == null || !await incremental.reuse(relative, file)) {
            final copied = await file.copy(destination.path);
            if (await copied.length() == 0) {
              throw StateError('Original is empty');
            }
          }
        }
        if (original.startsWith('content://')) {
          if (await destination.length() == 0) {
            throw StateError('Original is empty');
          }
          if (incremental != null &&
              await incremental.reuse(relative, destination)) {
            await destination.delete();
          }
        }
        sourceFiles[original] = relative;
        if (!original.startsWith('content://')) {
          final path = original.startsWith('file://')
              ? Uri.parse(original).toFilePath()
              : original;
          localPaths[path] = relative;
        }
      } catch (error) {
        if ((error is PlatformException && error.code == 'storage_full') ||
            (error is FileSystemException && error.osError?.errorCode == 28)) {
          rethrow;
        }
        final reason =
            error is PlatformException && error.code == 'folder_permission'
            ? 'Android permission revoked. Reconnect the original photo or document folder.'
            : failureMessage(error);
        warnings.add('Original unavailable: $original. $reason');
        if (await destination.exists()) await destination.delete();
      }
    }

    final db = sqlite3.open(dbFile.path, mode: OpenMode.readOnly);
    late Set<String> references;
    try {
      references = BackupArchive.referencedFiles(db);
    } finally {
      db.close();
    }
    final prefs = await SharedPreferences.getInstance();
    final settings = {
      for (final key in prefs.getKeys().where(safePreference))
        key: prefs.get(key),
    };
    references.addAll(BackupArchive.referencesIn(settings));
    // Include every owned original and cached attachment, even if a legacy
    // projection no longer points to it. Never include a live database, tokens,
    // temporary downloads, or the backup folder itself.
    final support = await getApplicationSupportDirectory();
    final documents = await getApplicationDocumentsDirectory();
    for (final root in [support, documents]) {
      await for (final entity in root.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final relative = entity.path.substring(root.path.length + 1);
        // Review staging and previous restored generations are not additional
        // shop originals. The active restored index is included separately.
        if (relative.startsWith('backup-review-') ||
            relative.startsWith('backup-safety/') ||
            relative.startsWith('restored-backup-')) {
          continue;
        }
        if (relative.startsWith('briskers_media/') ||
            relative.startsWith('attachment_cache/') ||
            RegExp(
              r'\.(pdf|jpg|jpeg|png|webp|heic|gif)$',
              caseSensitive: false,
            ).hasMatch(relative)) {
          references.add(entity.path);
        }
      }
    }
    final restoredOriginals = await RestoredAttachmentLookup.originals();
    references.addAll(restoredOriginals.values.map((file) => file.path));
    var examined = 0;
    for (final reference in references) {
      progress.value =
          'Preparing originals · ${++examined} of ${references.length}';
      await copyOriginal(reference);
    }
    // Retain the original deterministic cache identities through repeated
    // backup/restore generations, as well as the current physical paths.
    for (final entry in restoredOriginals.entries) {
      final copied = sourceFiles[entry.value.path];
      if (copied != null) sourceFiles[entry.key] = copied;
    }
    progress.value = 'Checking attachment coverage';
    final importStatus = prefs.getString(_expenseIqImportStatus);
    if (importStatus != null) {
      final status = jsonDecode(importStatus) as Map<String, dynamic>;
      if (status['business_id'] == businessId && status['complete'] != true) {
        warnings.add(
          'Expense IQ photo import is incomplete or has receipt links to review.',
        );
      }
    }
    final inventory = await OfflineAttachmentMirrorService().inventory(
      businessId,
    );
    if (inventory.available < inventory.known) {
      warnings.add(
        '${inventory.known - inventory.available} known cloud attachments are not stored on this device.',
      );
    }
    final settingsFile = File('${folder.path}/Settings/preferences.json');
    await settingsFile.parent.create(recursive: true);
    await settingsFile.writeAsString(jsonEncode(settings), flush: true);
    if (Platform.isAndroid) {
      progress.value = 'APK · Saving the installed app';
      try {
        await channel.invokeMethod<void>('copyApk', {
          'destination': '${folder.path}/App/Briskers.apk',
        });
      } on PlatformException catch (error) {
        if (error.code != 'apk_unsupported') rethrow;
        warnings.add(
          'The installed app uses split APKs. Keep its matching installer separately.',
        );
      }
    }
    progress.value = 'Verification · Sealing snapshot files';
    final info = await PackageInfo.fromPlatform();
    return BackupArchive.seal(
      folder,
      businessId: businessId,
      appVersion: '${info.version}+${info.buildNumber}',
      sourceFiles: sourceFiles,
      warnings: warnings,
      reusedFiles: incremental?.reusedFiles ?? const {},
    );
  }

  /// Downloads a chosen dated folder and verifies an isolated restore. No live
  /// records are modified by inspection or by a cancelled confirmation.
  static Future<Directory?> inspect(String businessId) async {
    await authorize(businessId);
    if (_busy) throw StateError('A backup or restore is already running');
    _busy = true;
    Directory? container;
    try {
      final tree = await channel.invokeMethod<String>('pickRestoreFolder');
      if (tree == null) return null;
      final root = await getApplicationSupportDirectory();
      container = await root.createTemp('backup-review-');
      progress.value = 'Reading and verifying backup';
      final imported = Directory('${container.path}/import');
      final prefs = await SharedPreferences.getInstance();
      final arguments = <String, Object?>{
        'tree': tree,
        'destination': imported.path,
        'repository': prefs.getString(rootKey),
        'businessId': businessId,
      };
      try {
        await channel.invokeMethod<void>('importFolder', arguments);
      } on PlatformException catch (error) {
        if (error.code != 'backup_repository_required') rethrow;
        progress.value = 'Select the folder containing Briskers_Backup';
        final repository = await channel.invokeMethod<String>(
          'pickBackupRepository',
        );
        if (repository == null) {
          await container.delete(recursive: true);
          progress.value = '';
          return null;
        }
        arguments['repository'] = repository;
        await channel.invokeMethod<void>('importFolder', arguments);
      }
      await BackupArchive.verify(imported, businessId: businessId);
      final restored = Directory('${container.path}/Restored');
      await BackupArchive.restoreTo(imported, restored, businessId: businessId);
      progress.value = 'Restore test passed';
      return imported;
    } catch (_) {
      progress.value = '';
      if (container != null && await container.exists()) {
        await container.delete(recursive: true);
      }
      rethrow;
    } finally {
      _busy = false;
    }
  }

  static Future<void> requestRestore(
    String businessId,
    Directory source,
  ) async {
    await authorize(businessId);
    await BackupArchive.verify(source, businessId: businessId);
    final prefs = await SharedPreferences.getInstance();
    // Restoring is a replacement, never a synchronization or a replay of wages.
    await prefs.setString('briskers_connection_mode', 'offline');
    BriskersConnectionModeController.instance.useSafeOfflineFallback();
    final request = jsonEncode({'business': businessId, 'source': source.path});
    // The presence check at bootstrap must not depend on the preferences plugin
    // that older devices sometimes fail to initialize. Publish this flag last.
    await prefs.setString(restoreRequest, request);
    final flag = await _restoreRequestFile();
    final pending = File('${flag.path}.part');
    await pending.writeAsString(request, flush: true);
    await pending.rename(flag.path);
  }

  static Future<void> cancelRequestedRestore() async {
    final flag = await _restoreRequestFile();
    if (await flag.exists()) await flag.delete();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(restoreRequest);
    // Preserve current database, safety snapshot, and every media original.
  }

  /// Runs at bootstrap before document caches, session/network initialization,
  /// and background scheduling. The SQL transaction keeps the live DB intact
  /// on any copy/schema failure. A safety snapshot is retained before replacement.
  static Future<void> applyRequestedRestore() async {
    final flag = await _restoreRequestFile();
    if (!await flag.exists()) return;
    final raw = await flag.readAsString();
    final prefs = await SharedPreferences.getInstance().timeout(
      const Duration(seconds: 8),
    );
    final request = jsonDecode(raw) as Map;
    final support = await getApplicationSupportDirectory();
    final source = Directory(request['source'] as String);
    final root = await support.resolveSymbolicLinks();
    final sourceRoot = await source.resolveSymbolicLinks();
    if (!sourceRoot.startsWith('$root/backup-review-')) {
      throw StateError('Invalid restore request');
    }
    final business = request['business'] as String;
    await BackupArchive.verify(source, businessId: business);
    String? committedTarget;
    final markerExists = await localDatabase
        .customSelect(
          "SELECT 1 FROM sqlite_master WHERE type='table' AND name='briskers_backup_restore_marker'",
        )
        .get();
    if (markerExists.isNotEmpty) {
      final markers = await localDatabase
          .customSelect('SELECT id,target FROM briskers_backup_restore_marker')
          .get();
      for (final marker in markers) {
        if (marker.read<String>('id') == sourceRoot) {
          committedTarget = marker.read<String>('target');
        }
      }
    }
    late Directory target;
    if (committedTarget != null) {
      // SQL already committed on a previous launch. Never apply it twice or
      // point records to a different set of restored originals after a crash.
      target = Directory(committedTarget);
      final canonical = await target.resolveSymbolicLinks();
      if (!canonical.startsWith('$root/restored-backup-')) {
        throw StateError('Invalid restored media location');
      }
    } else {
      target = Directory(
        '${support.path}/restored-backup-${DateTime.now().microsecondsSinceEpoch}',
      );
      final restored = await BackupArchive.restoreTo(
        source,
        target,
        businessId: business,
      );
      final original = File(
        '${support.path}/backup-safety/before-restore-${DateTime.now().microsecondsSinceEpoch}.sqlite',
      );
      await original.parent.create(recursive: true);
      await localDatabase.customStatement('VACUUM INTO ?', [original.path]);
      final oldDb = sqlite3.open(original.path, mode: OpenMode.readOnly);
      final newDb = sqlite3.open(restored.path, mode: OpenMode.readOnly);
      late Map<String, String> oldSchema, newSchema;
      late Map<String, Map<String, String>> oldObjects, newObjects;
      try {
        oldSchema = BackupArchive.schema(oldDb);
        newSchema = BackupArchive.schema(newDb);
        oldObjects = {
          for (final type in ['trigger', 'index', 'view'])
            type: BackupArchive.schemaObjects(oldDb, type),
        };
        newObjects = {
          for (final type in ['index', 'view', 'trigger'])
            type: BackupArchive.schemaObjects(newDb, type),
        };
        if (oldDb.userVersion != newDb.userVersion) {
          throw StateError(
            'Use the matching app version to restore this backup',
          );
        }
        final managed = localDatabase.allTables
            .map((table) => table.actualTableName)
            .toSet();
        for (final entry in oldSchema.entries) {
          if (!newSchema.containsKey(entry.key) &&
              !managed.contains(entry.key)) {
            // Lazy runtime tables may have been created after this backup.
            // They belong to the replaced state and can be recreated normally.
            continue;
          }
          if (newSchema[entry.key] != entry.value) {
            throw StateError('Database layout differs; restore stopped safely');
          }
        }
      } finally {
        oldDb.close();
        newDb.close();
      }
      await localDatabase.customStatement(
        'ATTACH DATABASE ? AS backup_restore',
        [restored.path],
      );
      try {
        await localDatabase.transaction(() async {
          await localDatabase.customStatement('PRAGMA defer_foreign_keys=ON');
          // Whole-database replacement must bypass row-edit/delete guards only
          // inside this atomic startup transaction. Reinstall the snapshot's
          // exact indices/views/guards before commit. Any error rolls all DDL
          // and data back, including the original immutable-payroll guards.
          for (final type in ['trigger', 'view', 'index']) {
            for (final name in oldObjects[type]!.keys) {
              await localDatabase.customStatement(
                'DROP ${type.toUpperCase()} ${BackupArchive.quote(name)}',
              );
            }
          }
          for (final entry in newSchema.entries) {
            if (!oldSchema.containsKey(entry.key)) {
              await localDatabase.customStatement(entry.value);
            }
          }
          for (final table in oldSchema.keys.where(
            (name) => !newSchema.containsKey(name),
          )) {
            await localDatabase.customStatement(
              'DROP TABLE ${BackupArchive.quote(table)}',
            );
          }
          for (final table in newSchema.keys) {
            await localDatabase.customStatement(
              'DELETE FROM ${BackupArchive.quote(table)}',
            );
          }
          for (final table in newSchema.keys) {
            final quoted = BackupArchive.quote(table);
            await localDatabase.customStatement(
              'INSERT INTO $quoted SELECT * FROM backup_restore.$quoted',
            );
          }
          for (final type in ['index', 'view', 'trigger']) {
            for (final sql in newObjects[type]!.values) {
              await localDatabase.customStatement(sql);
            }
          }
          if ((await localDatabase
                  .customSelect('PRAGMA foreign_key_check')
                  .get())
              .isNotEmpty) {
            throw StateError('Restore failed record-link verification');
          }
          await localDatabase.customStatement(
            'CREATE TABLE IF NOT EXISTS briskers_backup_restore_marker (id TEXT PRIMARY KEY, target TEXT NOT NULL)',
          );
          await localDatabase.customStatement(
            'DELETE FROM briskers_backup_restore_marker',
          );
          await localDatabase.customStatement(
            'INSERT INTO briskers_backup_restore_marker VALUES (?,?)',
            [sourceRoot, target.path],
          );
        });
      } finally {
        await localDatabase.customStatement('DETACH DATABASE backup_restore');
      }
    }
    final restoredSettings = jsonDecode(
      await File('${target.path}/Settings/preferences.json').readAsString(),
    ) as Map;
    for (final key in prefs.getKeys().where(safePreference)) {
      if (!restoredSettings.containsKey(key)) await prefs.remove(key);
    }
    for (final entry in restoredSettings.entries) {
      final key = entry.key as String;
      if (!safePreference(key)) continue;
      final value = entry.value;
      if (value is bool) {
        await prefs.setBool(key, value);
      } else if (value is int) {
        await prefs.setInt(key, value);
      } else if (value is double) {
        await prefs.setDouble(key, value);
      } else if (value is String) {
        await prefs.setString(key, value);
      } else if (value is List) {
        await prefs.setStringList(key, value.cast<String>());
      }
    }
    await prefs.setString('briskers_connection_mode', 'offline');
    await prefs.remove(restoreRequest);
    await flag.delete();
    await prefs.setString(
      'briskers_backup_restored_at_v1',
      DateTime.now().toUtc().toIso8601String(),
    );
  }

  static Future<void> automaticIfDue() async {
    if (Platform.isAndroid) await runScheduledBackups(DateTime.now());
  }

  static DateTime? _previousBackupTime(
    String? saved,
    String tree,
    String business, {
    bool fullOnly = false,
  }) {
    if (saved == null) return null;
    try {
      final status = jsonDecode(saved);
      if (status is! Map ||
          (status['destination'] != null && status['destination'] != tree) ||
          (status['business_id'] != null &&
              status['business_id'] != business) ||
          (fullOnly && status['incremental'] != false)) {
        return null;
      }
      return DateTime.tryParse(status['created_at']?.toString() ?? '');
    } on FormatException {
      return null;
    }
  }

  @visibleForTesting
  static Future<void> runScheduledBackups(DateTime now) async {
    if (_busy || _checkingSchedule) return;
    _checkingSchedule = true;
    String? weeklyFailure;
    try {
      final prefs = await SharedPreferences.getInstance();
      final daily = prefs.getBool(automaticKey) == true;
      final weekly = prefs.getBool(weeklyFullKey) == true;
      final tree = prefs.getString(rootKey);
      final business = prefs.getString(businessKey);
      if ((!daily && !weekly) || tree == null || business == null) return;
      final raw = prefs.getString(statusKey);
      final lastBackup = _previousBackupTime(raw, tree, business);
      final lastFull =
          DateTime.tryParse(
            prefs.getString(_lastFullKey(business, tree)) ?? '',
          ) ??
          _previousBackupTime(raw, tree, business, fullOnly: true);
      if (weekly &&
          (lastFull == null ||
              now.difference(lastFull) >= const Duration(days: 7))) {
        try {
          await create(business);
          return;
        } catch (error) {
          weeklyFailure = 'Weekly full backup failed. ${failureMessage(error)}';
        }
      }
      if (daily &&
          (lastBackup == null ||
              now.difference(lastBackup) >= const Duration(days: 1))) {
        await create(business, incremental: true);
      }
      if (weeklyFailure != null) progress.value = weeklyFailure;
    } catch (error) {
      progress.value = [
        ?weeklyFailure,
        'Automatic backup failed. ${failureMessage(error)}',
      ].join('\n');
    } finally {
      _checkingSchedule = false;
    }
  }
}

class BackupTransferProgress {
  BackupTransferProgress.fromNative(Map data)
    : operation = data['operation'] as String,
      copied = data['copied'] as int,
      total = data['total'] as int,
      transferred = data['bytes'] as int,
      checked = data['checked'] as int,
      verified = data['verified'] as int,
      totalBytes = data['totalBytes'] as int;

  final String operation;
  final int copied, total, transferred, checked, verified, totalBytes;

  double? get fraction => totalBytes == 0
      ? null
      : ((transferred + checked) / (2 * totalBytes)).clamp(0.0, 1.0).toDouble();

  static final _count = NumberFormat.decimalPattern('en_US');

  static String _size(int bytes) =>
      '${(bytes / 1048576).toStringAsFixed(1)} MiB (${_count.format(bytes)} bytes)';

  String get byteSummary =>
      '${_size(transferred)} transferred · ${_size(verified)} verified';

  String get description => operation == 'Checking saved files'
      ? '$operation · ${_count.format(copied)} of ${_count.format(total)}'
      : '$operation · Copying ${_count.format(copied)} of ${_count.format(total)} files'
            '\n$byteSummary';
}
