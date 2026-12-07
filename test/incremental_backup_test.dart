import 'dart:io';

import 'package:briskers_app/screens/settings/backup_settings_screen.dart';
import 'package:briskers_app/services/backup/backup_archive.dart';
import 'package:briskers_app/services/backup/backup_summary.dart';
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
    tester.view.padding = const FakeViewPadding(bottom: 48);
    tester.view.viewPadding = const FakeViewPadding(bottom: 48);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    SharedPreferences.setMockInitialValues({
      'briskers_backup_tree_v1': 'content://device/tree/saved-backups',
    });
    await tester.pumpWidget(
      const MaterialApp(home: BackupSettingsScreen(businessId: 'shop')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Create Full Backup'), findsOneWidget);
    expect(find.text('Create Incremental Backup'), findsOneWidget);
    expect(find.text('Daily incremental backup'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Weekly full backup'), 120);
    expect(
      tester
          .widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, 'Weekly full backup'),
          )
          .value,
      isFalse,
    );
    final footer = find.textContaining(
      'Copy the entire Briskers_Backup folder',
    );
    await tester.scrollUntilVisible(footer, 150);
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final restore = find.text('Check & Restore Backup');
    expect(
      tester.getRect(restore).bottom,
      lessThan(tester.getRect(footer).top),
    );
    expect(tester.getRect(footer).bottom, lessThanOrEqualTo(740 - 48 - 16));
    expect(tester.takeException(), isNull);
  });

  test(
    'each dated increment includes a complete database and reuses photos',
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
      final unchanged = await snapshot(
        'unchanged',
        'Carol',
        increment: IncrementalBackup(index('third', third)),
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
      const databasePath = IncrementalBackup.databasePath;
      for (final (name, manifest, customer) in [
        ('second', second, 'Bobby'),
        ('third', third, 'Carol'),
        ('unchanged', unchanged, 'Carol'),
      ]) {
        final folder = dates[name]!;
        final database = File('${folder.path}/$databasePath');
        expect(manifest.containsKey('database_parts'), isFalse);
        expect(manifest['stored_files'], isNot(contains(databasePath)));
        expect(
          await Directory('${folder.path}/DatabasePages').exists(),
          isFalse,
        );
        expect(
          await BackupArchive.digest(database),
          manifest['files'][databasePath]['sha256'],
        );
        final restored = sqlite3.open(database.path, mode: OpenMode.readOnly);
        try {
          BackupArchive.checkDatabase(restored);
          expect(
            restored.select('SELECT name FROM customers').single['name'],
            customer,
          );
          expect(restored.select('SELECT name FROM deleted_items'), isEmpty);
        } finally {
          restored.close();
        }
      }
      expect(thirdFiles[databasePath], unchanged['files'][databasePath]);
      expect(summarizeBackup(unchanged)['written_files'], 1);
      expect(
        summarizeBackup(unchanged)['written_bytes'],
        unchanged['files'][databasePath]['bytes'],
      );
    },
  );
}
