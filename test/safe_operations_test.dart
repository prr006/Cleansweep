import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cleansweep/core.dart';
import 'package:cleansweep/safe_operations.dart';

void main() {
  late Directory sandbox;
  late Database db;
  late Directory root;
  late Directory quarantine;
  late SafeOperations operations;
  setUp(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    sandbox = await Directory.systemTemp.createTemp('cleansweep-ops-');
    root = Directory('${sandbox.path}/scan');
    await root.create();
    quarantine = Directory('${sandbox.path}/app/quarantine');
    await quarantine.create(recursive: true);
    db = await databaseFactoryFfi.openDatabase('${sandbox.path}/test.sqlite');
    await db.execute(
      'CREATE TABLE quarantine(id INTEGER PRIMARY KEY AUTOINCREMENT, original TEXT NOT NULL, stored TEXT NOT NULL, bytes INTEGER NOT NULL, sha256 TEXT NOT NULL, modified TEXT NOT NULL, created TEXT NOT NULL, state TEXT NOT NULL)',
    );
    await db.execute(
      'CREATE TABLE protected_paths(path TEXT PRIMARY KEY, is_directory INTEGER NOT NULL DEFAULT 0)',
    );
    operations = SafeOperations(
      db,
      root.path,
      quarantineDirectory: quarantine.path,
    );
  });
  tearDown(() async {
    await db.close();
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });
  Future<FoundFile> makeCandidate(String path) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsString('synthetic disposable temp payload');
    final stat = await file.stat();
    return FoundFile(
      file,
      stat.size,
      Safety.green,
      'Cache',
      'test candidate',
      stat.modified,
    );
  }

  test(
    'quarantine requires explicit confirmation and preserves source',
    () async {
      final candidate = await makeCandidate('${root.path}/.cache/sample.tmp');
      await expectLater(
        operations.quarantine([candidate], confirmed: false),
        throwsA(isA<StateError>()),
      );
      expect(await candidate.file.exists(), isTrue);
    },
  );
  test(
    'confirmed quarantine verifies integrity and restore restores content',
    () async {
      final candidate = await makeCandidate('${root.path}/.cache/sample.tmp');
      expect(await operations.quarantine([candidate], confirmed: true), 1);
      expect(await candidate.file.exists(), isFalse);
      final rows = await operations.quarantineEntries();
      expect(rows.single['state'], 'quarantined');
      final stored = File(rows.single['stored'] as String);
      expect(await digest(stored), rows.single['sha256']);
      await operations.restore((rows.single['id'] as num).toInt());
      expect(
        await candidate.file.readAsString(),
        'synthetic disposable temp payload',
      );
      expect(
        (await operations.quarantineEntries()).single['state'],
        'restored',
      );
    },
  );
  test('restore conflict never overwrites existing destination', () async {
    final candidate = await makeCandidate('${root.path}/.cache/sample.tmp');
    await operations.quarantine([candidate], confirmed: true);
    await candidate.file.writeAsString('keep this conflicting user file');
    final row = (await operations.quarantineEntries()).single;
    await expectLater(
      operations.restore((row['id'] as num).toInt()),
      throwsA(isA<StateError>()),
    );
    expect(
      await candidate.file.readAsString(),
      'keep this conflicting user file',
    );
  });
  test(
    'changed size or modification metadata since scan is rejected',
    () async {
      final candidate = await makeCandidate(
        '${root.path}/.cache/changed-before.tmp',
      );
      await candidate.file.writeAsString(
        'changed after scanner snapshot with different content',
      );
      await expectLater(
        operations.quarantine([candidate], confirmed: true),
        throwsA(isA<StateError>()),
      );
      expect(await candidate.file.exists(), isTrue);
    },
  );
  test('manually protected paths cannot be quarantined', () async {
    final candidate = await makeCandidate('${root.path}/.cache/sample.tmp');
    await operations.protectPath(candidate.path);
    await expectLater(
      operations.quarantine([candidate], confirmed: true),
      throwsA(isA<StateError>()),
    );
    expect(await candidate.file.exists(), isTrue);
  });
  test(
    'protected directory rules include descendants and explicit removal takes effect',
    () async {
      final candidate = await makeCandidate(
        '${root.path}/.cache/nested/file.tmp',
      );
      final protectedDir = '${root.path}/.cache/nested';
      await operations.protectPath(protectedDir, directory: true);
      await expectLater(
        operations.quarantine([candidate], confirmed: true),
        throwsA(isA<StateError>()),
      );
      await operations.removeProtection(protectedDir);
      expect(await operations.quarantine([candidate], confirmed: true), 1);
    },
  );
  test(
    'paths outside scan root and non-GREEN classifications are rejected',
    () async {
      final outside = await makeCandidate(
        '${sandbox.path}/outside/.cache/external.tmp',
      );
      await expectLater(
        operations.quarantine([outside], confirmed: true),
        throwsA(isA<StateError>()),
      );
      final yellow = FoundFile(
        outside.file,
        outside.size,
        Safety.yellow,
        'Academic',
        'review',
        outside.modified,
      );
      await expectLater(
        operations.quarantine([yellow], confirmed: true),
        throwsA(isA<StateError>()),
      );
      final red = FoundFile(
        outside.file,
        outside.size,
        Safety.red,
        'Protected',
        'automatic red',
        outside.modified,
      );
      await expectLater(
        operations.quarantine([red], confirmed: true),
        throwsA(isA<StateError>()),
      );
      expect(await outside.file.exists(), isTrue);
    },
  );
  test(
    'exclusive destination conflict preserves source and interrupted metadata',
    () async {
      final candidate = await makeCandidate('${root.path}/.cache/conflict.tmp');
      final blocked = File('${quarantine.path}/blocked');
      await blocked.writeAsString('keep existing destination');
      final conflictingOps = SafeOperations(
        db,
        root.path,
        quarantineDirectory: quarantine.path,
        quarantineIdGenerator: (_) => 'blocked',
      );
      await expectLater(
        conflictingOps.quarantine([candidate], confirmed: true),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        await candidate.file.readAsString(),
        'synthetic disposable temp payload',
      );
      expect(await blocked.readAsString(), 'keep existing destination');
      expect(
        (await conflictingOps.quarantineEntries()).single['state'],
        'interrupted',
      );
      await conflictingOps.reconcileInterrupted();
      expect(
        (await conflictingOps.quarantineEntries()).single['state'],
        'interrupted_copy_corrupt',
      );
    },
  );
  test(
    'partial multi-file quarantine reports first success and second failure independently',
    () async {
      final first = await makeCandidate('${root.path}/.cache/first.tmp');
      final second = await makeCandidate('${root.path}/.cache/second.tmp');
      await File('${quarantine.path}/blocked-second').writeAsString('existing');
      final partial = SafeOperations(
        db,
        root.path,
        quarantineDirectory: quarantine.path,
        quarantineIdGenerator: (i) =>
            i == 0 ? 'first-success' : 'blocked-second',
      );
      await expectLater(
        partial.quarantine([first, second], confirmed: true),
        throwsA(isA<FileSystemException>()),
      );
      expect(await first.file.exists(), isFalse);
      expect(await second.file.exists(), isTrue);
      final rows = await partial.quarantineEntries();
      expect(
        rows.map((r) => r['state']),
        containsAll(['quarantined', 'interrupted']),
      );
    },
  );
  test(
    'database state-update failure leaves evidence for later reconciliation',
    () async {
      final candidate = await makeCandidate(
        '${root.path}/.cache/db-failure.tmp',
      );
      await db.execute(
        "CREATE TRIGGER fail_quarantine_commit BEFORE UPDATE OF state ON quarantine WHEN NEW.state='quarantined' BEGIN SELECT RAISE(ABORT, 'synthetic db failure'); END",
      );
      await expectLater(
        operations.quarantine([candidate], confirmed: true),
        throwsA(anything),
      );
      final row = (await operations.quarantineEntries()).single;
      expect(row['state'], 'interrupted');
      expect(await candidate.file.exists(), isFalse);
      await db.execute('DROP TRIGGER fail_quarantine_commit');
      await operations.reconcileInterrupted();
      expect(
        (await operations.quarantineEntries()).single['state'],
        'quarantined',
      );
    },
  );
  test(
    'source modification during copy preserves both source and verified copy',
    () async {
      final candidate = await makeCandidate('${root.path}/.cache/changed.tmp');
      final changingOps = SafeOperations(
        db,
        root.path,
        quarantineDirectory: quarantine.path,
        afterCopyForTesting: (source) async {
          await source.writeAsString('changed during operation');
        },
      );
      await expectLater(
        changingOps.quarantine([candidate], confirmed: true),
        throwsA(isA<FileSystemException>()),
      );
      expect(await candidate.file.readAsString(), 'changed during operation');
      final row = (await changingOps.quarantineEntries()).single;
      expect(row['state'], 'interrupted');
      await changingOps.reconcileInterrupted();
      expect(
        (await changingOps.quarantineEntries()).single['state'],
        'source_changed_copy_verified',
      );
    },
  );
  test(
    'quarantine rejects a symlink path component when platform permits links',
    () async {
      final target = Directory('${root.path}/target');
      await target.create();
      final real = await makeCandidate('${target.path}/.cache/item.tmp');
      final link = Link('${root.path}/link');
      try {
        await link.create(target.path);
      } on FileSystemException {
        return;
      } on UnsupportedError {
        return;
      }
      final linked = File('${link.path}/.cache/item.tmp');
      final stat = await linked.stat();
      final item = FoundFile(
        linked,
        stat.size,
        Safety.green,
        'Cache',
        'symlink test',
        stat.modified,
      );
      await expectLater(
        operations.quarantine([item], confirmed: true),
        throwsA(isA<StateError>()),
      );
      expect(await real.file.exists(), isTrue);
    },
  );
  test(
    'reconcile reports missing quarantine data without deleting anything',
    () async {
      final candidate = await makeCandidate('${root.path}/.cache/missing.tmp');
      await operations.quarantine([candidate], confirmed: true);
      final row = (await operations.quarantineEntries()).single;
      await File(row['stored'] as String).delete();
      await operations.reconcileInterrupted();
      expect(
        (await operations.quarantineEntries()).single['state'],
        'quarantine_missing',
      );
    },
  );
  test(
    'reconcile interrupted move after source removal only marks verified copy quarantined',
    () async {
      final candidate = await makeCandidate('${root.path}/.cache/removed.tmp');
      final hash = await digest(candidate.file);
      final stored = File('${quarantine.path}/recover');
      await candidate.file.copy(stored.path);
      await candidate.file.delete();
      await db.insert('quarantine', {
        'original': candidate.path,
        'stored': stored.path,
        'bytes': candidate.size,
        'sha256': hash,
        'modified': candidate.modified.toIso8601String(),
        'created': DateTime.now().toIso8601String(),
        'state': 'moving',
      });
      await operations.reconcileInterrupted();
      expect(
        (await operations.quarantineEntries()).single['state'],
        'quarantined',
      );
    },
  );
  test(
    'invalid quarantine metadata and repeated restore are rejected safely',
    () async {
      final candidate = await makeCandidate('${root.path}/.cache/restore.tmp');
      await operations.quarantine([candidate], confirmed: true);
      final row = (await operations.quarantineEntries()).single;
      final id = (row['id'] as num).toInt();
      await operations.restore(id);
      await expectLater(operations.restore(id), throwsA(isA<StateError>()));
      final invalid = await db.insert('quarantine', {
        'original': '/tmp/synthetic',
        'stored': '/outside/not-managed',
        'bytes': 3,
        'sha256': List.filled(64, 'b').join(),
        'modified': candidate.modified.toIso8601String(),
        'created': DateTime.now().toIso8601String(),
        'state': 'quarantined',
      });
      await expectLater(
        operations.restore(invalid),
        throwsA(isA<StateError>()),
      );
    },
  );
  test(
    'restore destination creation failure retains verified quarantine copy',
    () async {
      final candidate = await makeCandidate(
        '${root.path}/.cache/blocked-parent/file.tmp',
      );
      await operations.quarantine([candidate], confirmed: true);
      await Directory(
        '${root.path}/.cache/blocked-parent',
      ).delete(recursive: true);
      await File(
        '${root.path}/.cache/blocked-parent',
      ).writeAsString('blocking parent');
      final row = (await operations.quarantineEntries()).single;
      await expectLater(
        operations.restore((row['id'] as num).toInt()),
        throwsA(isA<FileSystemException>()),
      );
      expect(await File(row['stored'] as String).exists(), isTrue);
      expect(row['state'], 'quarantined');
    },
  );
  test('restore refuses a tampered quarantine copy', () async {
    final candidate = await makeCandidate('${root.path}/.cache/sample.tmp');
    await operations.quarantine([candidate], confirmed: true);
    final row = (await operations.quarantineEntries()).single;
    await File(row['stored'] as String).writeAsString('tampered');
    await expectLater(
      operations.restore((row['id'] as num).toInt()),
      throwsA(isA<StateError>()),
    );
    expect(await File(row['stored'] as String).exists(), isTrue);
  });
  test(
    'permanent removal requires explicit confirmation and verifies hash',
    () async {
      final candidate = await makeCandidate('${root.path}/.cache/sample.tmp');
      await operations.quarantine([candidate], confirmed: true);
      final row = (await operations.quarantineEntries()).single;
      final id = (row['id'] as num).toInt();
      await expectLater(
        operations.permanentlyRemove(id, confirmed: false),
        throwsA(isA<StateError>()),
      );
      final stored = File(row['stored'] as String);
      expect(await stored.exists(), isTrue);
      await operations.permanentlyRemove(id, confirmed: true);
      expect(await stored.exists(), isFalse);
    },
  );
}
