import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'core.dart';
import 'file_guard.dart';
import 'cleanup_discovery.dart';

/// Explicitly invoked, individual-file quarantine. The caller must present a
/// complete preview and obtain confirmation before calling quarantine().
class SafeOperations {
  SafeOperations(
    this.db,
    this.root, {
    String? quarantineDirectory,
    String Function(int index)? quarantineIdGenerator,
    Future<void> Function(File source)? afterCopyForTesting,
  })  : _quarantineDirectoryOverride = quarantineDirectory,
        _quarantineIdGenerator = quarantineIdGenerator ??
            ((i) => '${DateTime.now().microsecondsSinceEpoch}-$i'),
        _afterCopyForTesting = afterCopyForTesting;
  final Database db;
  final String root;
  final String? _quarantineDirectoryOverride;
  final String Function(int index) _quarantineIdGenerator;
  // Fault-injection seam used only by isolated filesystem tests.
  final Future<void> Function(File source)? _afterCopyForTesting;

  static const schemaVersion = 4;

  static Future<Database> openDatabase({
    String? databasePath,
    int version = schemaVersion,
  }) async {
    final support = databasePath == null
        ? await getApplicationSupportDirectory()
        : Directory(p.dirname(p.absolute(databasePath)));
    final q = Directory(p.join(support.path, 'quarantine'));
    await checkComponents(q.path);
    await q.create(recursive: true);
    final dbPath = databasePath ?? p.join(support.path, 'cleansweep.db');
    await checkComponents(p.absolute(dbPath));
    return databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: version,
        singleInstance: false,
        onCreate: (d, _) async => _createSchema(d, version),
        onUpgrade: (d, old, next) async {
          if (old < 2 && next >= 2) await _createVersion2Tables(d);
          if (old < 3 && next >= 3)
            await d.execute(
              "ALTER TABLE scans ADD COLUMN status TEXT NOT NULL DEFAULT 'completed'",
            );
          if (old < 4 && next >= 4) await _version4(d);
        },
      ),
    );
  }

  static Future<void> _createVersion2Tables(DatabaseExecutor d) async {
    await d.execute(
      'CREATE TABLE IF NOT EXISTS quarantine(id INTEGER PRIMARY KEY AUTOINCREMENT, original TEXT NOT NULL, stored TEXT NOT NULL, bytes INTEGER NOT NULL, sha256 TEXT NOT NULL, modified TEXT NOT NULL, created TEXT NOT NULL, state TEXT NOT NULL)',
    );
    await d.execute(
      'CREATE TABLE IF NOT EXISTS protected_paths(path TEXT PRIMARY KEY, is_directory INTEGER NOT NULL DEFAULT 0)',
    );
    await d.execute(
      'CREATE TABLE IF NOT EXISTS cleanup_history(id INTEGER PRIMARY KEY AUTOINCREMENT, path TEXT, action TEXT, at TEXT, result TEXT)',
    );
  }

  static Future<void> _createSchema(DatabaseExecutor d, int version) async {
    final status =
        version >= 3 ? ", status TEXT NOT NULL DEFAULT 'completed'" : '';
    await d.execute(
      'CREATE TABLE scans(id INTEGER PRIMARY KEY, root TEXT, at TEXT, files INTEGER, bytes INTEGER, errors INTEGER$status)',
    );
    if (version >= 2) await _createVersion2Tables(d);
    if (version >= 4) await _version4(d);
  }

  static Future<void> _version4(DatabaseExecutor d) async {
    await d.execute(
        'CREATE TABLE snapshots(scan_id INTEGER NOT NULL,path TEXT NOT NULL,bytes INTEGER NOT NULL,category TEXT NOT NULL,safety TEXT NOT NULL,modified TEXT NOT NULL)');
    await d.execute('CREATE INDEX snapshot_scan ON snapshots(scan_id)');
    await d.execute(
        'CREATE TABLE preferences(name TEXT PRIMARY KEY,value INTEGER NOT NULL)');
    // State and audit record commit together, including recovery transitions.
    for (final event in ['INSERT', 'UPDATE']) {
      await d.execute("""CREATE TRIGGER audit_$event AFTER $event ON quarantine
   ${event == 'UPDATE' ? 'WHEN OLD.state <> NEW.state' : ''}
   BEGIN INSERT INTO cleanup_history(path,action,at,result) VALUES(NEW.original,${event == 'INSERT' ? "'quarantine'" : "OLD.state"},datetime('now','localtime'),NEW.state); END""");
    }
  }

  Future<void> saveScan(ScanResult scan, {bool details = true}) async {
    await db.transaction((txn) async {
      final id = await txn.insert('scans', {
        'root': root,
        'at': DateTime.now().toIso8601String(),
        'files': scan.files.length,
        'bytes': scan.total,
        'errors': scan.errors,
        'status': scan.cancelled ? 'cancelled' : 'completed'
      });
      if (!details) return;
      final batch = txn.batch();
      for (final f in scan.files.take(1000)) {
        batch.insert('snapshots', {
          'scan_id': id,
          'path': f.path,
          'bytes': f.size,
          'category': f.category,
          'safety': f.safety.name,
          'modified': f.modified.toIso8601String()
        });
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> logFailure(String path, String action, Object error) async {
    await db.insert('cleanup_history', {
      'path': path,
      'action': action,
      'at': DateTime.now().toIso8601String(),
      'result': 'Failed: $error'
    });
  }

  Future<String> _quarantineDirectory() async {
    if (_quarantineDirectoryOverride != null)
      return p.normalize(p.absolute(_quarantineDirectoryOverride));
    final support = await getApplicationSupportDirectory();
    return p.normalize(p.absolute(p.join(support.path, 'quarantine')));
  }

  String _normalizedPath(String path) => p.normalize(p.absolute(path));

  String _comparisonPath(String path) => Platform.isWindows
      ? _normalizedPath(path).toLowerCase()
      : _normalizedPath(path);

  /// Windows-style lexical comparison is exposed for deterministic tests even
  /// when tests run on a non-Windows host. It does not resolve reparse points.
  static bool windowsPathWithin(
    String parent,
    String child, {
    bool allowSame = true,
  }) {
    final root = p.windows.normalize(p.windows.absolute(parent)).toLowerCase();
    final target = p.windows.normalize(p.windows.absolute(child)).toLowerCase();
    late final String rel;
    try {
      rel = p.windows.relative(target, from: root);
    } on ArgumentError {
      // Different drive roots (or different UNC shares) have no safe relative path.
      return false;
    }
    if (rel == '.') return allowSame;
    return !p.windows.isAbsolute(rel) &&
        rel != '..' &&
        !rel.startsWith('..${p.windows.separator}');
  }

  bool _isSameOrWithin(String parent, String child, {bool allowSame = true}) {
    if (Platform.isWindows)
      return windowsPathWithin(parent, child, allowSame: allowSame);
    final rel = p.relative(
      _normalizedPath(child),
      from: _normalizedPath(parent),
    );
    if (rel == '.') return allowSame;
    return !p.isAbsolute(rel) &&
        rel != '..' &&
        !rel.startsWith('..${p.separator}');
  }

  Future<void> _assertManagedPath(String path) async {
    final root = await _quarantineDirectory();
    if (!p.isAbsolute(path) ||
        _comparisonPath(p.dirname(path)) != _comparisonPath(root) ||
        !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(p.basename(path)))
      throw StateError('Invalid quarantine location');
    await checkComponents(path);
  }

  Future<void> _copyExclusive(File source, File target) async {
    await checkComponents(source.path);
    await checkComponents(target.path);
    if (Platform.isWindows) return copyWindows(source.path, target.path);
    // Create with exclusive mode so a pre-existing destination is never
    // overwritten. Dart's path APIs cannot eliminate every attacker-controlled
    // replace/symlink race between creation and opening; quarantine lives in
    // app-private storage, but native handle-relative APIs are needed for a
    // complete adversarial guarantee on Windows and POSIX.
    await target.create(exclusive: true);
    try {
      await source.openRead().pipe(target.openWrite());
    } catch (_) {
      // Preserve partial evidence for reconciliation; the source is untouched.
      rethrow;
    }
  }

  Future<void> protectPath(String path, {bool directory = false}) async {
    await db.insert(
        'protected_paths',
        {
          'path': p.normalize(p.absolute(path)),
          'is_directory': directory ? 1 : 0,
        },
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<Map<String, Object?>>> protectedPaths() =>
      db.query('protected_paths', orderBy: 'path COLLATE NOCASE');

  Future<void> removeProtection(String path) async {
    await db.delete(
      'protected_paths',
      where: 'path = ?',
      whereArgs: [p.normalize(p.absolute(path))],
    );
  }

  Future<List<Map<String, Object?>>> quarantineEntries() =>
      db.query('quarantine', orderBy: 'created DESC');

  /// Non-destructive recovery inspection. Never deletes either copy. It only
  /// updates a record to describe verified on-disk state; ambiguous states stay
  /// explicitly marked for manual review.
  Future<void> reconcileInterrupted() async {
    final rows = await db.query(
      'quarantine',
      where: "state NOT IN ('restored', 'removed')",
    );
    for (final row in rows) {
      final id = (row['id'] as num).toInt();
      final original = row['original'] as String;
      final stored = row['stored'] as String;
      final expected = row['sha256'] as String;
      var state = 'recovery_required';
      try {
        await _assertManagedPath(stored);
        await checkComponents(original);
        final sourceType = await FileSystemEntity.type(
          original,
          followLinks: false,
        );
        final storedType = await FileSystemEntity.type(
          stored,
          followLinks: false,
        );
        final sourceExists = sourceType == FileSystemEntityType.file;
        final storedExists = storedType == FileSystemEntityType.file;
        final sourceValid =
            sourceExists && await digest(File(original)) == expected;
        final storedValid =
            storedExists && await digest(File(stored)) == expected;
        final oldState = row['state'] as String;
        const quarantineFamily = {
          'moving',
          'interrupted',
          'interrupted_duplicate',
          'source_changed_copy_verified',
          'failed_source_preserved',
          'interrupted_copy_corrupt',
          'quarantined',
          'quarantine_missing',
          'quarantine_corrupt',
          'quarantine_missing_source_available',
        };
        const restoreFamily = {
          'restoring',
          'restore_interrupted',
          'restore_duplicate',
          'restore_target_unverified_source_safe',
          'restore_copy_corrupt',
          'restored_copy_conflict',
        };
        if (quarantineFamily.contains(oldState)) {
          if (!sourceExists && storedValid)
            state = 'quarantined';
          else if (sourceValid && storedValid)
            state = 'interrupted_duplicate';
          else if (sourceValid && !storedExists)
            state = 'failed_source_preserved';
          else if (sourceExists && storedValid && !sourceValid)
            state = 'source_changed_copy_verified';
          else if (sourceValid && storedExists)
            state =
                oldState.startsWith('quarantine_') || oldState == 'quarantined'
                    ? 'quarantine_corrupt'
                    : 'interrupted_copy_corrupt';
          else if (storedExists)
            state = 'quarantine_corrupt';
          else
            state = 'quarantine_missing';
        } else if (restoreFamily.contains(oldState)) {
          if (sourceValid && !storedExists)
            state = 'restored';
          else if (!sourceExists && storedValid)
            state = 'quarantined';
          else if (sourceValid && storedValid)
            state = 'restore_duplicate';
          else if (storedValid && sourceExists)
            state = 'restore_target_unverified_source_safe';
          else if (sourceValid && storedExists)
            state = 'restore_copy_corrupt';
          else
            state = 'recovery_required';
        } else {
          // Unknown/invalid metadata never becomes success merely because one
          // copy happens to hash correctly. Keep it pending explicit review.
          state = 'recovery_required';
        }
      } catch (_) {
        state = 'invalid_metadata_or_inaccessible';
      }
      await db.update(
        'quarantine',
        {'state': state},
        where: 'id = ? AND state = ?',
        whereArgs: [id, row['state']],
      );
    }
  }

  Future<void> clearScanHistory() async => db.transaction((txn) async {
        await txn.delete('snapshots');
        await txn.delete('scans');
      });

  Future<bool> _isUserProtected(String path) async {
    final normalized = p.normalize(p.absolute(path));
    final rows = await db.query('protected_paths');
    for (final row in rows) {
      final protected = row['path'] as String;
      if (_isSameOrWithin(protected, normalized, allowSame: true) &&
          (row['is_directory'] == 1 ||
              _comparisonPath(normalized) == _comparisonPath(protected)))
        return true;
    }
    return false;
  }

  Future<void> _validate(FoundFile item) async {
    if (item.safety != Safety.green)
      throw StateError(
        'Only GREEN candidates can be quarantined. YELLOW, RED, and UNKNOWN are excluded.',
      );
    final path = _normalizedPath(item.path);
    final selectedRoot = _normalizedPath(root);
    if (!_isSameOrWithin(selectedRoot, path, allowSame: false))
      throw StateError('Path is outside the selected scan root.');
    if (await _isUserProtected(path))
      throw StateError('The path is on the user-protected list.');
    if (_isSameOrWithin(await _quarantineDirectory(), path))
      throw StateError('Managed file');
    try {
      await checkComponents(item.path);
    } on FileSystemException catch (e) {
      throw StateError('Unsafe source path: $e');
    }
    // Never treat temporary-looking project outputs as general-purpose junk.
    if (item is! CleanupFinding) {
      var dir = p.dirname(path);
      while (p.dirname(dir) != dir) {
        for (final marker in [
          '.git',
          'pubspec.yaml',
          'package.json',
          'pyproject.toml',
          'build.gradle',
          'Cargo.toml',
          'CMakeLists.txt'
        ]) {
          if (await FileSystemEntity.type(p.join(dir, marker),
                  followLinks: false) !=
              FileSystemEntityType.notFound)
            throw StateError('Inside a development project: $dir');
        }
        dir = p.dirname(dir);
      }
    }
    if (item is CleanupFinding) {
      if (!p.equals(item.scope, selectedRoot))
        throw StateError('Cache scope mismatch');
      await item.recheck();
    } else if (SafetyEngine.classify(path, item.modified) != Safety.green) {
      throw StateError('Automatic safety policy refused this path');
    }
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file)
      throw StateError('Only regular files can be quarantined.');
  }

  Future<int> quarantine(
    List<FoundFile> items, {
    required bool confirmed,
  }) async {
    if (!confirmed) throw StateError('Explicit confirmation is required.');
    if (items.isEmpty) return 0;
    // Validate the entire selection before any operation; no folder operations.
    for (final item in items) {
      await _validate(item);
    }
    var completed = 0;
    for (final item in items) {
      await _validate(item); // revalidate immediately before mutation
      final source = File(item.path);
      final stat = await source.stat();
      if (stat.size != item.size || stat.modified != item.modified)
        throw StateError('File changed since scan: ${item.path}');
      final hash = await digest(source);
      final afterHash = await source.stat();
      if (afterHash.size != item.size || afterHash.modified != item.modified)
        throw StateError(
          'File changed while its checksum was being calculated: ${item.path}',
        );
      final quarantineDir = await _quarantineDirectory();
      await checkComponents(quarantineDir);
      await Directory(quarantineDir).create(recursive: true);
      final id = _quarantineIdGenerator(completed);
      final destination = p.join(quarantineDir, id);
      await _assertManagedPath(destination);
      final record = await db.insert('quarantine', {
        'original': item.path,
        'stored': destination,
        'bytes': stat.size,
        'sha256': hash,
        'modified': stat.modified.toIso8601String(),
        'created': DateTime.now().toIso8601String(),
        'state': 'moving',
      });
      try {
        await _copyExclusive(source, File(destination));
        await _afterCopyForTesting?.call(source);
        if (await digest(File(destination)) != hash)
          throw FileSystemException(
            'Integrity verification failed',
            destination,
          );
        // Recheck source content immediately before deletion to catch concurrent changes.
        final finalHash = await digest(source);
        final finalStat = await source.stat();
        if (finalHash != hash ||
            finalStat.size != item.size ||
            finalStat.modified != item.modified)
          throw FileSystemException(
            'Source changed during quarantine; original was retained',
            item.path,
          );
        // Only delete the source after verified copy. If deletion fails, retain
        // both copies and mark operation interrupted for explicit recovery.
        await removeVerified(source, hash, () async {
          await _assertManagedPath(destination);
          if (await digest(File(destination)) != hash)
            throw StateError('Quarantine copy no longer verifies');
          if (item is CleanupFinding) await item.recheck();
          await _guardRemoval(source.path, destination);
        });
        await db.update(
          'quarantine',
          {'state': 'quarantined'},
          where: 'id = ?',
          whereArgs: [record],
        );
        completed++;
      } catch (_) {
        await db.update(
          'quarantine',
          {'state': 'interrupted'},
          where: 'id = ?',
          whereArgs: [record],
        );
        rethrow;
      }
    }
    return completed;
  }

  Future<void> _guardRemoval(String original, String stored) async {
    await checkComponents(original);
    await _assertManagedPath(stored);
    if (await _isUserProtected(original) || await _isUserProtected(stored))
      throw StateError('Manual protection prevents removal');
  }

  Future<void> restore(int id) async {
    final rows = await db.query(
      'quarantine',
      where: 'id = ? AND state = ?',
      whereArgs: [id, 'quarantined'],
    );
    if (rows.isEmpty) throw StateError('Quarantine entry is unavailable.');
    final row = rows.single;
    final original = row['original'] as String;
    final stored = row['stored'] as String;
    final expected = row['sha256'] as String;
    await _assertManagedPath(stored);
    if (!p.isAbsolute(original) ||
        _isSameOrWithin(await _quarantineDirectory(), original))
      throw StateError('Quarantine metadata contains an invalid restore path.');
    await _guardRemoval(original, stored);
    final storedType = await FileSystemEntity.type(stored, followLinks: false);
    if (storedType != FileSystemEntityType.file ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(expected))
      throw StateError('Quarantine file or integrity metadata is invalid.');
    if (await digest(File(stored)) != expected)
      throw StateError(
        'Quarantine file failed integrity verification; original data was not changed.',
      );
    // Check existing ancestors for links before creating missing directories.
    var parent = p.dirname(_normalizedPath(original));
    while (true) {
      final type = await FileSystemEntity.type(parent, followLinks: false);
      if (type == FileSystemEntityType.link)
        throw StateError('Restore path contains a symbolic link.');
      final next = p.dirname(parent);
      if (next == parent) break;
      parent = next;
    }
    if (await FileSystemEntity.type(original, followLinks: false) !=
        FileSystemEntityType.notFound)
      throw StateError(
        'Restore conflict: destination already exists; no file was overwritten.',
      );
    final dest = File(original);
    await dest.parent.create(recursive: true);
    await db.update(
      'quarantine',
      {'state': 'restoring'},
      where: 'id = ?',
      whereArgs: [id],
    );
    try {
      await _copyExclusive(File(stored), dest);
      if (await digest(dest) != expected)
        throw FileSystemException(
          'Restored file failed integrity check; both copies are retained for review.',
          original,
        );
      await dest.setLastModified(DateTime.parse(row['modified'] as String));
      await removeVerified(File(stored), expected, () async {
        if (await digest(dest) != expected)
          throw StateError('Restore destination changed');
        await _guardRemoval(original, stored);
      });
      await db.update(
        'quarantine',
        {'state': 'restored'},
        where: 'id = ?',
        whereArgs: [id],
      );
    } catch (_) {
      await db.update(
        'quarantine',
        {'state': 'restore_interrupted'},
        where: 'id = ?',
        whereArgs: [id],
      );
      rethrow;
    }
  }

  Future<void> permanentlyRemove(int id, {required bool confirmed}) async {
    if (!confirmed)
      throw StateError('Explicit permanent-removal confirmation is required.');
    final rows = await db.query(
      'quarantine',
      where: 'id = ? AND state = ?',
      whereArgs: [id, 'quarantined'],
    );
    if (rows.isEmpty) throw StateError('Quarantine entry is unavailable.');
    final row = rows.single;
    final stored = File(row['stored'] as String);
    await _assertManagedPath(stored.path);
    if (await FileSystemEntity.type(stored.path, followLinks: false) !=
        FileSystemEntityType.file)
      throw StateError('Quarantined file is unavailable.');
    if (await digest(stored) != row['sha256'])
      throw StateError(
        'Quarantined file failed integrity verification; it was not removed.',
      );
    final original = row['original'] as String;
    final safety = SafetyEngine.classify(
        original, DateTime.parse(row['modified'] as String),
        dedicatedCache: true);
    if (safety == Safety.red || safety == Safety.yellow)
      throw StateError(
          'Current safety rules protect this original; restore instead.');
    await _guardRemoval(original, stored.path);
    if (await FileSystemEntity.type(original, followLinks: false) !=
        FileSystemEntityType.notFound)
      throw StateError('Original path in use; check both copies');
    await removeVerified(stored, row['sha256'] as String,
        () => _guardRemoval(original, stored.path));
    await db.update(
      'quarantine',
      {'state': 'removed'},
      where: 'id = ?',
      whereArgs: [id],
    );
  }
}
