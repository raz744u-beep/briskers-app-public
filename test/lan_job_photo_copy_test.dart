import 'dart:io';

import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/services/lan_job_photo_copy.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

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
    expect(await receiver.select(receiver.syncOutbox).get(), isEmpty);
  });
}
