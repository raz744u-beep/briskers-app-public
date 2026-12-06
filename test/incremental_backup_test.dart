import 'dart:io';

import 'package:briskers_app/screens/settings/backup_settings_screen.dart';
import 'package:briskers_app/services/backup/backup_archive.dart';
import 'package:briskers_app/services/backup/incremental_backup.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  testWidgets('backup actions fit the existing screen at phone width', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 740);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      'briskers_backup_tree_v1': 'content://device/tree/saved-backups',
    });
    await tester.pumpWidget(
      const MaterialApp(home: BackupSettingsScreen(businessId: 'shop')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Create Full Backup'), findsOneWidget);
    expect(find.text('Create Incremental Backup'), findsOneWidget);
    expect(find.text('Automatic daily backup'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test(
    'two dated increments keep only new bytes and reconstruct record edits',
    () async {
      final root = await Directory.systemTemp.createTemp('incremental-backup-');
      addTearDown(() => root.delete(recursive: true));
      final dates = <String, Directory>{};

      Future<Map<String, dynamic>> snapshot(
        String name,
        String customer, {
        IncrementalBackup? increment,
        bool initial = false,
      }) async {
        final folder = await Directory('${root.path}/$name').create();
        dates[name] = folder;
        final database = File(
          '${folder.path}/${IncrementalBackup.databasePath}',
        );
        await database.parent.create();
        final db = sqlite3.open(database.path);
        try {
          db.execute('CREATE TABLE customers (name TEXT NOT NULL)');
          db.execute('INSERT INTO customers VALUES (?)', [customer]);
          // Keep a few database blocks stable while updating the first page.
          db.execute('CREATE TABLE stable_image (image BLOB NOT NULL)');
          db.execute('INSERT INTO stable_image VALUES (zeroblob(3100000))');
          db.execute('CREATE TABLE deleted_items (name TEXT NOT NULL)');
          if (initial) db.execute("INSERT INTO deleted_items VALUES ('old')");
        } finally {
          db.close();
        }
        final settings = File('${folder.path}/Settings/preferences.json');
        await settings.parent.create();
        await settings.writeAsString('{}');
        final photos = await Directory('${folder.path}/Photos').create();
        final original = await File(
          '${root.path}/original.jpg',
        ).writeAsBytes([1, 2, 3]);
        if (increment == null ||
            !await increment.reuse('Photos/original.jpg', original)) {
          await original.copy('${photos.path}/original.jpg');
        }
        if (!initial) {
          final newPhoto = await File(
            '${root.path}/new.jpg',
          ).writeAsBytes([4, 5, 6]);
          if (increment == null ||
              !await increment.reuse('Photos/new.jpg', newPhoto)) {
            await newPhoto.copy('${photos.path}/new.jpg');
          }
        } else {
          await File('${photos.path}/removed.jpg').writeAsBytes([7, 8, 9]);
        }
        final manifest = await BackupArchive.seal(
          folder,
          businessId: 'shop',
          appVersion: '1',
          sourceFiles: {},
          warnings: [],
          reusedFiles: increment?.reusedFiles ?? const {},
        );
        if (increment != null) await increment.prepare(folder, manifest);
        return manifest;
      }

      Map<String, String> index(String name, Map<String, dynamic> manifest) {
        final files = manifest['files'] as Map;
        final stored = manifest['stored_files'] as Map? ?? {};
        return {
          for (final entry in files.entries)
            if (entry.key != IncrementalBackup.databasePath ||
                !manifest.containsKey('database_parts'))
              '${entry.value['bytes']}:${entry.value['sha256']}':
                  (stored[entry.key] as String?) ?? '$name/${entry.key}',
        };
      }

      final baseline = await snapshot('base', 'Alice', initial: true);
      final second = await snapshot(
        'second',
        'Bobby',
        increment: IncrementalBackup(index('base', baseline)),
      );
      final third = await snapshot(
        'third',
        'Carol',
        increment: IncrementalBackup(index('second', second)),
      );
      final secondStorage = second['stored_files'] as Map;
      final thirdStorage = third['stored_files'] as Map;
      final thirdFiles = third['files'] as Map;
      expect(
        await BackupArchive.verify(dates['base']!, businessId: 'shop'),
        baseline,
      );
      expect(secondStorage['Photos/original.jpg'], 'base/Photos/original.jpg');
      expect(thirdStorage['Photos/original.jpg'], 'base/Photos/original.jpg');
      expect(thirdStorage['Photos/new.jpg'], 'second/Photos/new.jpg');
      expect(thirdFiles.containsKey('Photos/removed.jpg'), isFalse);
      expect(
        await File('${dates['third']!.path}/Photos/original.jpg').exists(),
        isFalse,
      );
      expect(
        await File('${dates['second']!.path}/Photos/new.jpg').readAsBytes(),
        [4, 5, 6],
      );
      expect(
        await File('${dates['third']!.path}/Photos/new.jpg').exists(),
        isFalse,
      );
      expect(
        thirdStorage.keys.where((key) => key.startsWith('DatabasePages/')),
        isNotEmpty,
      );

      final reconstructed = File('${root.path}/restored.sqlite');
      final output = reconstructed.openWrite();
      for (final part in third['database_parts'] as List) {
        final location = thirdStorage[part] as String? ?? 'third/$part';
        final directory = dates[location.split('/').first]!;
        final original = File(
          '${directory.path}/${location.substring(location.indexOf('/') + 1)}',
        );
        await output.addStream(original.openRead());
      }
      await output.close();
      expect(
        await BackupArchive.digest(reconstructed),
        thirdFiles[IncrementalBackup.databasePath]['sha256'],
      );
      final restored = sqlite3.open(
        reconstructed.path,
        mode: OpenMode.readOnly,
      );
      try {
        BackupArchive.checkDatabase(restored);
        expect(
          restored.select('SELECT name FROM customers').single['name'],
          'Carol',
        );
        expect(restored.select('SELECT name FROM deleted_items'), isEmpty);
      } finally {
        restored.close();
      }
    },
  );
}
