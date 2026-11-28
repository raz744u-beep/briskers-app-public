import 'dart:io';
import 'dart:convert';

import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/services/lan_job_photo_copy.dart';
import 'package:briskers_app/services/local_attachment_cache.dart';
import 'package:briskers_app/services/local_financial_cache.dart' as financial;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _SavedAttachment extends LocalAttachmentCache {
  _SavedAttachment(this.file);
  final File file;

  @override
  Future<File?> existing(String bucket, String key) async =>
      bucket == 'photos' && key == 'key' ? file : null;
}

void main() {
  test('retries an incomplete photo and preserves the saved copy', () async {
    final source = BriskersLocalDatabase(NativeDatabase.memory());
    final receiver = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    addTearDown(receiver.close);
    final root = await Directory.systemTemp.createTemp('lan-photo-test-');
    addTearDown(() => root.delete(recursive: true));
    final original = await File(
      '${root.path}/original',
    ).writeAsBytes([1, 2, 3]);
    for (final db in [source, receiver]) {
      await db.customStatement(
        "INSERT INTO local_jobs (id,business_id,access_scope,title,status) "
        "VALUES ('job','shop','full','Service','open')",
      );
      await db.customStatement(
        "INSERT INTO local_pre_inspections (id,business_id,job_id) "
        "VALUES ('inspection','shop','job')",
      );
      await db.customStatement(
        "INSERT INTO local_pre_inspection_photos "
        "(id,business_id,inspection_id,attachment_id,storage_bucket,storage_key,byte_size,local_file_path) "
        "VALUES ('photo','shop','inspection','attachment','photos','key',3,?)",
        [db == source ? original.path : null],
      );
    }
    final offered = await LanJobPhotoCopy(
      source,
      directory: () async => root,
    ).offer('shop');
    expect(offered, hasLength(1));
    final copy = LanJobPhotoCopy(receiver, directory: () async => root);
    final keys = offered.keys.toSet();
    await expectLater(
      copy.copyMissing('shop', keys, (_) async => [1]),
      throwsFormatException,
    );
    expect(
      (await receiver.select(receiver.localPreInspectionPhotos).getSingle())
          .localFilePath,
      isNull,
    );
    expect(
      await copy.copyMissing(
        'shop',
        keys,
        (key) => offered[key]!.readAsBytes(),
      ),
      1,
    );
    final saved =
        (await receiver.select(receiver.localPreInspectionPhotos).getSingle())
            .localFilePath!;
    expect(await File(saved).readAsBytes(), [1, 2, 3]);
    expect(
      await copy.copyMissing(
        'shop',
        keys,
        (_) async => throw StateError('Unexpected fetch'),
      ),
      0,
    );
    for (final db in [source, receiver]) {
      await db.customStatement(
        "UPDATE local_jobs SET vehicle_id='car' WHERE id='job'",
      );
      await db.customStatement(
        "INSERT INTO local_findings (id,business_id,vehicle_id,found_job_id,body,status) "
        "VALUES ('finding','shop','car','job','Brake wear','unresolved')",
      );
      await db.customStatement(
        "INSERT INTO local_finding_photos "
        "(id,business_id,finding_id,attachment_id,storage_bucket,storage_key,byte_size,local_file_path) "
        "VALUES ('photo','shop','finding','attachment','photos','key',3,?)",
        [db == source ? original.path : null],
      );
    }
    await source.customStatement(
      "UPDATE local_finding_photos SET local_file_path=NULL WHERE id='photo'",
    );
    final withFinding = await LanJobPhotoCopy(
      source,
      directory: () async => root,
      cache: _SavedAttachment(original),
    ).offer('shop');
    expect(withFinding, hasLength(2));
    await receiver.customStatement(
      "UPDATE local_findings SET repair_job_id='different-job' WHERE id='finding'",
    );
    expect(
      await copy.copyMissing(
        'shop',
        withFinding.keys.toSet(),
        (_) async => throw StateError('Unexpected fetch'),
      ),
      0,
    );
    await receiver.customStatement(
      "UPDATE local_findings SET repair_job_id=NULL WHERE id='finding'",
    );
    expect(
      await copy.copyMissing(
        'shop',
        withFinding.keys.toSet(),
        (key) => withFinding[key]!.readAsBytes(),
      ),
      1,
    );
    final findingPhoto = await receiver
        .select(receiver.localFindingPhotos)
        .getSingle();
    expect(await File(findingPhoto.localFilePath!).readAsBytes(), [1, 2, 3]);
    expect(
      (await receiver.select(receiver.localPreInspectionPhotos).getSingle())
          .localFilePath,
      saved,
    );
    for (final db in [source, receiver]) {
      await db.customStatement(
        "INSERT INTO local_financial_cache (business_id,cache_key,payload_json) "
        "VALUES ('shop','transaction_detail_expense',?)",
        [
          jsonEncode({
            'id': 'expense',
            'business_id': 'shop',
            'direction': 'expense',
            'amount': db == receiver ? 42 : 55,
            'attachments': [
              {
                'id': 'receipt',
                'bucket': 'photos',
                'key': 'key',
                'byte_size': 3,
                if (db == source) 'local_file_path': original.path,
              },
            ],
          }),
        ],
      );
    }
    final withReceipt = await LanJobPhotoCopy(
      source,
      directory: () async => root,
      cache: _SavedAttachment(original),
    ).offer('shop');
    expect(withReceipt, hasLength(3));
    expect(
      await copy.copyMissing(
        'shop',
        withReceipt.keys.toSet(),
        (key) => withReceipt[key]!.readAsBytes(),
      ),
      1,
    );
    final detail = jsonDecode(
      (await receiver.select(receiver.localFinancialCache).getSingle())
          .payloadJson,
    );
    expect(detail['amount'], 42);
    expect(
      await File(
        detail['attachments'][0]['local_file_path'] as String,
      ).readAsBytes(),
      [1, 2, 3],
    );
    expect(
      await copy.copyMissing(
        'shop',
        withReceipt.keys.toSet(),
        (_) async => throw StateError('Unexpected fetch'),
      ),
      0,
    );
    final expenseCache = financial.LocalFinancialCache(database: receiver);
    await expenseCache.saveTransactionDetail('shop', 'expense', {
      'id': 'expense',
      'direction': 'expense',
      'amount': 42,
      'attachments': [
        {'id': 'receipt', 'bucket': 'photos', 'key': 'key', 'byte_size': 3},
      ],
    });
    final refreshed = await expenseCache.loadTransactionDetail(
      'shop',
      'expense',
    );
    expect(
      refreshed!['attachments'][0]['local_file_path'],
      detail['attachments'][0]['local_file_path'],
    );
    expect(await receiver.select(receiver.syncOutbox).get(), isEmpty);
  });
}
