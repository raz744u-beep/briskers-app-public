import 'dart:convert';
import 'dart:io';

import 'package:briskers_app/screens/settings/backup_settings_screen.dart';
import 'package:briskers_app/services/backup/backup_record_changes.dart';
import 'package:briskers_app/services/backup/backup_summary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  final details = summarizeBackup(
    {
      'files': {
        'Database/briskers_local.sqlite': {'bytes': 1500},
        'DatabasePages/part-00000000.bin': {'bytes': 1000},
        'DatabasePages/part-00000001.bin': {'bytes': 500},
        'Settings/preferences.json': {'bytes': 12},
        'Photos/new.jpg': {'bytes': 25},
        'Photos/prior.jpeg': {'bytes': 100},
        'Receipts/new.png': {'bytes': 20},
        'Receipts/invoice.pdf': {'bytes': 40},
      },
      'database_parts': [
        'DatabasePages/part-00000000.bin',
        'DatabasePages/part-00000001.bin',
      ],
      'stored_files': {
        'DatabasePages/part-00000000.bin':
            'backup-base/DatabasePages/part-00000000.bin',
        'Photos/prior.jpeg': 'backup-base/Photos/prior.jpeg',
        'Settings/preferences.json': 'backup-base/Settings/preferences.json',
      },
    },
    baseline: {
      'previousFiles': 4,
      'previousBytes': 1640,
      'previousCreatedAt': '2026-12-05T16:00:00Z',
    },
    recordChanges: {
      'Vehicles': {'added': 5, 'updated': 0, 'removed': 0},
      'Invoices': {'added': 3, 'updated': 1, 'removed': 0},
    },
  );

  test(
    'restore totals and transferred payload count database blocks correctly',
    () {
      expect(details['previous_files'], 4);
      expect(details['previous_bytes'], 1640);
      expect(details['current_files'], 6);
      expect(details['current_bytes'], 1697);
      expect(details['written_files'], 4);
      expect(details['written_bytes'], 585);
      expect(details['photos_copied'], 2);
      expect(details['photos_reused'], 1);
    },
  );

  test(
    'counts record changes by ID, including invoice details and expenses',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'backup-record-counts-',
      );
      addTearDown(() => root.delete(recursive: true));

      String stage(String name, {required bool latest}) {
        final path = '${root.path}/$name.sqlite';
        final db = sqlite3.open(path);
        try {
          db.execute('''
          CREATE TABLE local_vehicles (
            id TEXT PRIMARY KEY, business_id TEXT, label TEXT, row_version INTEGER
          );
          CREATE TABLE local_documents (
            id TEXT PRIMARY KEY, business_id TEXT, kind TEXT
          );
          CREATE TABLE local_document_details (cache_key TEXT PRIMARY KEY, payload_json TEXT);
          CREATE TABLE local_financial_cache (
            business_id TEXT, cache_key TEXT, payload_json TEXT
          );
        ''');
          db.execute(
            "INSERT INTO local_vehicles VALUES ('unchanged','shop','car',?)",
            [latest ? 2 : 1],
          );
          db.execute(
            "INSERT INTO local_vehicles VALUES ('other','other-shop',?,1)",
            [name],
          );
          db.execute(
            "INSERT INTO local_documents VALUES ('invoice-edit','shop','invoice')",
          );
          db.execute(
            "INSERT INTO local_document_details VALUES ('briskers_document_detail_shop_invoice-edit',?)",
            [
              jsonEncode({
                'items': [latest ? 'new part' : 'old part'],
              }),
            ],
          );
          db.execute(
            "INSERT INTO local_financial_cache VALUES ('shop','transactions_snapshot',?)",
            [
              jsonEncode([
                {
                  'id': 'expense',
                  'direction': 'expense',
                  'amount': latest ? 25 : 20,
                },
              ]),
            ],
          );
          if (latest) {
            for (var i = 0; i < 5; i++) {
              db.execute(
                "INSERT INTO local_vehicles VALUES (?,'shop','added',1)",
                ['new-$i'],
              );
            }
            for (var i = 0; i < 3; i++) {
              db.execute(
                "INSERT INTO local_documents VALUES (?,'shop','invoice')",
                ['invoice-$i'],
              );
            }
          } else {
            db.execute(
              "INSERT INTO local_documents VALUES ('old','shop','estimate')",
            );
          }
          return path;
        } finally {
          db.close();
        }
      }

      final before = stage('before', latest: false);
      final after = stage('after', latest: true);
      expect(BackupRecordChanges.compare(before, after, 'shop'), {
        'Vehicles': {'added': 5, 'updated': 0, 'removed': 0},
        'Estimates': {'added': 0, 'updated': 0, 'removed': 1},
        'Invoices': {'added': 3, 'updated': 1, 'removed': 0},
        'Expenses': {'added': 0, 'updated': 1, 'removed': 0},
      });
    },
  );

  testWidgets(
    'backup details show counts, before and after, and copied photos at phone width',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 740);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({
        'briskers_backup_status_v1': jsonEncode({
          'created_at': '2026-12-06T17:30:00Z',
          'complete': true,
          'files': 6,
          'incremental': true,
          'summary': details,
        }),
      });
      await tester.pumpWidget(
        const MaterialApp(home: BackupSettingsScreen(businessId: 'shop')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('View backup details'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('4 files · 1,640 bytes', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('6 files · 1,697 bytes', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('4 files · 585 bytes', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('2 copied · 1 reused', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('5 added', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('3 added · 1 updated', findRichText: true),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
