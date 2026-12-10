import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cleansweep/core.dart';
import 'package:cleansweep/safe_operations.dart';

void main() {
  late Directory sandbox, quarantine;
  late Database db;
  late SafeOperations ops;
  setUp(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    sandbox = await Directory.systemTemp.createTemp('cleansweep-reconcile-');
    quarantine = Directory('${sandbox.path}/app/quarantine');
    await quarantine.create(recursive: true);
    db = await databaseFactoryFfi.openDatabase(
      '${sandbox.path}/metadata.sqlite',
    );
    await db.execute(
      'CREATE TABLE quarantine(id INTEGER PRIMARY KEY AUTOINCREMENT, original TEXT NOT NULL, stored TEXT NOT NULL, bytes INTEGER NOT NULL, sha256 TEXT NOT NULL, modified TEXT NOT NULL, created TEXT NOT NULL, state TEXT NOT NULL)',
    );
    ops = SafeOperations(
      db,
      sandbox.path,
      quarantineDirectory: quarantine.path,
    );
  });
  tearDown(() async {
    await db.close();
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  Future<int> record(
    String state, {
    String? originalContent,
    String? storedContent,
    String? expectedContent,
    bool invalidPath = false,
  }) async {
    final original =
        '${sandbox.path}/original-${DateTime.now().microsecondsSinceEpoch}-${(await db.query('quarantine')).length}';
    final stored = invalidPath
        ? '${sandbox.path}/outside.bin'
        : '${quarantine.path}/copy-${(await db.query('quarantine')).length}';
    if (originalContent != null)
      await File(original).writeAsString(originalContent);
    if (storedContent != null) await File(stored).writeAsString(storedContent);
    final hashContent =
        expectedContent ?? originalContent ?? storedContent ?? 'expected';
    final hashFile = File(
      '${sandbox.path}/hash-${(await db.query('quarantine')).length}',
    );
    await hashFile.writeAsString(hashContent);
    final hash = await digest(hashFile);
    await hashFile.delete();
    return db.insert('quarantine', {
      'original': original,
      'stored': stored,
      'bytes': hashContent.length,
      'sha256': hash,
      'modified': DateTime.now().toIso8601String(),
      'created': DateTime.now().toIso8601String(),
      'state': state,
    });
  }

  test(
    'all recovery states are rechecked idempotently without deleting evidence',
    () async {
      final expectations = <int, String>{};
      expectations[await record(
            'interrupted_duplicate',
            originalContent: 'same',
            storedContent: 'same',
          )] =
          'interrupted_duplicate';
      expectations[await record(
            'source_changed_copy_verified',
            originalContent: 'changed',
            storedContent: 'expected',
            expectedContent: 'expected',
          )] =
          'source_changed_copy_verified';
      expectations[await record(
            'failed_source_preserved',
            originalContent: 'expected',
          )] =
          'failed_source_preserved';
      expectations[await record(
            'interrupted_copy_corrupt',
            originalContent: 'expected',
            storedContent: 'bad',
          )] =
          'interrupted_copy_corrupt';
      expectations[await record(
            'restore_duplicate',
            originalContent: 'same',
            storedContent: 'same',
          )] =
          'restore_duplicate';
      expectations[await record(
            'restore_target_unverified_source_safe',
            originalContent: 'different',
            storedContent: 'expected',
            expectedContent: 'expected',
          )] =
          'restore_target_unverified_source_safe';
      expectations[await record(
            'restore_copy_corrupt',
            originalContent: 'expected',
            storedContent: 'bad',
          )] =
          'restore_copy_corrupt';
      expectations[await record('recovery_required')] = 'recovery_required';
      expectations[await record(
            'invalid_metadata_or_inaccessible',
            storedContent: 'expected',
            invalidPath: true,
          )] =
          'invalid_metadata_or_inaccessible';
      expectations[await record('quarantine_missing')] = 'quarantine_missing';
      expectations[await record(
            'quarantine_corrupt',
            storedContent: 'bad',
            expectedContent: 'expected',
          )] =
          'quarantine_corrupt';
      final before = (await Directory(
        sandbox.path,
      ).list(recursive: true).map((e) => e.path).toList())..sort();
      await ops.reconcileInterrupted();
      for (final entry in expectations.entries) {
        final row = (await db.query(
          'quarantine',
          where: 'id = ?',
          whereArgs: [entry.key],
        )).single;
        expect(row['state'], entry.value);
      }
      final afterFirst = await db.query('quarantine');
      await ops.reconcileInterrupted();
      for (final entry in expectations.entries) {
        final row = (await db.query(
          'quarantine',
          where: 'id = ?',
          whereArgs: [entry.key],
        )).single;
        expect(row['state'], entry.value);
      }
      expect(
        (await Directory(
          sandbox.path,
        ).list(recursive: true).map((e) => e.path).toList())..sort(),
        before,
      );
      expect(afterFirst.length, expectations.length);
    },
  );

  test(
    'valid quarantine source loss is not represented as restore success',
    () async {
      final stored = File('${quarantine.path}/verified');
      await stored.writeAsString('payload');
      final hash = await digest(stored);
      final id = await db.insert('quarantine', {
        'original': '${sandbox.path}/missing-original',
        'stored': stored.path,
        'bytes': 7,
        'sha256': hash,
        'modified': DateTime.now().toIso8601String(),
        'created': DateTime.now().toIso8601String(),
        'state': 'moving',
      });
      await ops.reconcileInterrupted();
      final row = (await db.query(
        'quarantine',
        where: 'id = ?',
        whereArgs: [id],
      )).single;
      expect(row['state'], 'quarantined');
      expect(await File(row['stored'] as String).exists(), isTrue);
    },
  );

  test(
    'quarantine record with verified source but absent copy remains a failure',
    () async {
      final source = File('${sandbox.path}/source');
      await source.writeAsString('safe original');
      final hash = await digest(source);
      final id = await db.insert('quarantine', {
        'original': source.path,
        'stored': '${quarantine.path}/absent',
        'bytes': 12,
        'sha256': hash,
        'modified': DateTime.now().toIso8601String(),
        'created': DateTime.now().toIso8601String(),
        'state': 'moving',
      });
      await ops.reconcileInterrupted();
      final row = (await db.query(
        'quarantine',
        where: 'id = ?',
        whereArgs: [id],
      )).single;
      expect(row['state'], 'failed_source_preserved');
      expect(await source.readAsString(), 'safe original');
    },
  );
}
