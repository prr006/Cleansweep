import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cleansweep/safe_operations.dart';

void main() {
  late Directory sandbox;
  setUp(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    sandbox = await Directory.systemTemp.createTemp('cleansweep-db-');
  });
  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });
  String dbPath() => '${sandbox.path}/cleansweep.sqlite';

  test(
    'fresh database creates v4 schema and persists protection/quarantine rows',
    () async {
      final db = await SafeOperations.openDatabase(databasePath: dbPath());
      try {
        final version = await db.getVersion();
        expect(version, SafeOperations.schemaVersion);
        final tables = await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table'",
        );
        final names = tables.map((r) => r['name']).toSet();
        expect(
          names,
          containsAll([
            'scans',
            'protected_paths',
            'quarantine',
            'cleanup_history',
          ]),
        );
        await db.insert('protected_paths', {
          'path': '/synthetic/protected',
          'is_directory': 1,
        });
        await db.insert('quarantine', {
          'original': '/synthetic/file',
          'stored': '/app/quarantine/a',
          'bytes': 4,
          'sha256': List.filled(64, 'a').join(),
          'modified': '2020-01-01T00:00:00.000',
          'created': '2020-01-01T00:00:00.000',
          'state': 'quarantined',
        });
      } finally {
        await db.close();
      }
      final reopened = await SafeOperations.openDatabase(
        databasePath: dbPath(),
      );
      try {
        expect(
          (await reopened.query('protected_paths')).single['path'],
          '/synthetic/protected',
        );
        expect(
          (await reopened.query('quarantine')).single['state'],
          'quarantined',
        );
      } finally {
        await reopened.close();
      }
    },
  );

  test('version 1 to version 2 preserves existing scan history', () async {
    final v1 = await databaseFactoryFfi.openDatabase(
      dbPath(),
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE scans(id INTEGER PRIMARY KEY, root TEXT, at TEXT, files INTEGER, bytes INTEGER, errors INTEGER)',
          );
        },
      ),
    );
    await v1.insert('scans', {
      'root': '/synthetic/old',
      'at': '2021-02-03',
      'files': 3,
      'bytes': 42,
      'errors': 1,
    });
    await v1.close();
    final v2 = await SafeOperations.openDatabase(
      databasePath: dbPath(),
      version: 2,
    );
    try {
      expect(await v2.getVersion(), 2);
      expect((await v2.query('scans')).single['root'], '/synthetic/old');
      expect(
        (await v2.rawQuery(
          "SELECT name FROM sqlite_master WHERE name='protected_paths'",
        ))
            .length,
        1,
      );
    } finally {
      await v2.close();
    }
  });

  test(
    'version 2 to version 3 adds default status without losing history',
    () async {
      final v1 = await databaseFactoryFfi.openDatabase(
        dbPath(),
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, _) async {
            await db.execute(
              'CREATE TABLE scans(id INTEGER PRIMARY KEY, root TEXT, at TEXT, files INTEGER, bytes INTEGER, errors INTEGER)',
            );
          },
        ),
      );
      await v1.insert('scans', {
        'root': '/synthetic/preserved',
        'at': '2022-03-04',
        'files': 7,
        'bytes': 99,
        'errors': 2,
      });
      await v1.close();
      final v2 = await SafeOperations.openDatabase(
        databasePath: dbPath(),
        version: 2,
      );
      await v2.close();
      final v3 = await SafeOperations.openDatabase(databasePath: dbPath());
      try {
        final row = (await v3.query('scans')).single;
        expect(row['root'], '/synthetic/preserved');
        expect(row['files'], 7);
        expect(row['status'], 'completed');
        await v3.insert('scans', {
          'root': '/synthetic/new',
          'at': '2024-01-01',
          'files': 1,
          'bytes': 2,
          'errors': 0,
          'status': 'cancelled',
        });
        expect(
          (await v3.query(
            'scans',
            where: 'root = ?',
            whereArgs: ['/synthetic/new'],
          ))
              .single['status'],
          'cancelled',
        );
      } finally {
        await v3.close();
      }
    },
  );
}
