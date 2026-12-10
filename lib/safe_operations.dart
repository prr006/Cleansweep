import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'core.dart';

/// Explicitly invoked, individual-file quarantine. The caller must present a
/// complete preview and obtain confirmation before calling quarantine().
class SafeOperations {
  SafeOperations(this.db, this.root, {String? quarantineDirectory}) : _quarantineDirectoryOverride = quarantineDirectory;
  final Database db;
  final String root;
  final String? _quarantineDirectoryOverride;

  static Future<Database> openDatabase() async {
    final support = await getApplicationSupportDirectory();
    final q = Directory(p.join(support.path, 'quarantine'));
    await q.create(recursive: true);
    final database = await databaseFactory.openDatabase(p.join(support.path, 'cleansweep.db'), options: OpenDatabaseOptions(version: 3, onCreate: (d, _) async {
      await d.execute('CREATE TABLE scans(id INTEGER PRIMARY KEY, root TEXT, at TEXT, files INTEGER, bytes INTEGER, errors INTEGER, status TEXT NOT NULL DEFAULT 'completed')');
      await d.execute('CREATE TABLE quarantine(id INTEGER PRIMARY KEY AUTOINCREMENT, original TEXT NOT NULL, stored TEXT NOT NULL, bytes INTEGER NOT NULL, sha256 TEXT NOT NULL, modified TEXT NOT NULL, created TEXT NOT NULL, state TEXT NOT NULL)');
      await d.execute('CREATE TABLE protected_paths(path TEXT PRIMARY KEY, is_directory INTEGER NOT NULL DEFAULT 0)');
      await d.execute('CREATE TABLE cleanup_history(id INTEGER PRIMARY KEY AUTOINCREMENT, path TEXT, action TEXT, at TEXT, result TEXT)');
    }, onUpgrade: (d, old, _) async {
      if (old < 2) {
        await d.execute('CREATE TABLE IF NOT EXISTS quarantine(id INTEGER PRIMARY KEY AUTOINCREMENT, original TEXT NOT NULL, stored TEXT NOT NULL, bytes INTEGER NOT NULL, sha256 TEXT NOT NULL, modified TEXT NOT NULL, created TEXT NOT NULL, state TEXT NOT NULL)');
        await d.execute('CREATE TABLE IF NOT EXISTS protected_paths(path TEXT PRIMARY KEY, is_directory INTEGER NOT NULL DEFAULT 0)');
        await d.execute('CREATE TABLE IF NOT EXISTS cleanup_history(id INTEGER PRIMARY KEY AUTOINCREMENT, path TEXT, action TEXT, at TEXT, result TEXT)');
      }
      if (old < 3) await d.execute("ALTER TABLE scans ADD COLUMN status TEXT NOT NULL DEFAULT 'completed'");
    }));
    return database;
  }

  Future<String> _quarantineDirectory() async {
    if (_quarantineDirectoryOverride != null) return p.normalize(p.absolute(_quarantineDirectoryOverride!));
    final support = await getApplicationSupportDirectory();
    return p.normalize(p.absolute(p.join(support.path, 'quarantine')));
  }

  Future<void> _assertManagedPath(String path) async {
    if (!p.isWithin(await _quarantineDirectory(), p.normalize(p.absolute(path)))) {
      throw StateError('Quarantine metadata points outside the managed quarantine directory.');
    }
  }

  Future<void> _copyExclusive(File source, File target) async {
    // Reserve the destination atomically. File.copy() would overwrite an
    // existing file if a path appeared between checking and copying.
    await target.create(exclusive: true);
    try {
      await source.openRead().pipe(target.openWrite());
    } catch (_) {
      if (await target.exists()) await target.delete();
      rethrow;
    }
  }

  Future<void> protectPath(String path, {bool directory = false}) async {
    await db.insert('protected_paths', {'path': p.normalize(p.absolute(path)), 'is_directory': directory ? 1 : 0}, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<Map<String, Object?>>> protectedPaths() => db.query('protected_paths', orderBy: 'path COLLATE NOCASE');

  Future<void> removeProtection(String path) async {
    await db.delete('protected_paths', where: 'path = ?', whereArgs: [p.normalize(p.absolute(path))]);
  }

  Future<List<Map<String, Object?>>> quarantineEntries() => db.query('quarantine', orderBy: 'created DESC');

  Future<void> clearScanHistory() async => db.delete('scans');

  Future<bool> _isUserProtected(String path) async {
    final normalized = p.normalize(p.absolute(path));
    final rows = await db.query('protected_paths');
    for (final row in rows) {
      final protected = row['path'] as String;
      if (normalized == protected || (row['is_directory'] == 1 && p.isWithin(protected, normalized))) return true;
    }
    return false;
  }

  Future<void> _validate(FoundFile item) async {
    if (item.safety != Safety.green) throw StateError('Only GREEN candidates can be quarantined. YELLOW, RED, and UNKNOWN are excluded.');
    final path = p.normalize(p.absolute(item.path));
    final selectedRoot = p.normalize(p.absolute(root));
    if (!p.isWithin(selectedRoot, path)) throw StateError('Path is outside the selected scan root.');
    if (await _isUserProtected(path)) throw StateError('The path is on the user-protected list.');
    // Refuse symlinks in any path component, not merely the leaf.
    var cursor = path;
    while (cursor != selectedRoot && p.isWithin(selectedRoot, cursor)) {
      if (await FileSystemEntity.type(cursor, followLinks: false) == FileSystemEntityType.link) throw StateError('Symbolic links are not eligible.');
      cursor = p.dirname(cursor);
    }
    if (await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.file) throw StateError('Only regular files can be quarantined.');
  }

  Future<int> quarantine(List<FoundFile> items, {required bool confirmed}) async {
    if (!confirmed) throw StateError('Explicit confirmation is required.');
    if (items.isEmpty) return 0;
    // Validate the entire selection before any operation; no folder operations.
    for (final item in items) { await _validate(item); }
    var completed = 0;
    for (final item in items) {
      await _validate(item); // revalidate immediately before mutation
      final source = File(item.path);
      final stat = await source.stat();
      if (stat.size != item.size || stat.modified != item.modified) throw StateError('File changed since scan: ${item.path}');
      final hash = await digest(source);
      final quarantineDir = await _quarantineDirectory();
      await Directory(quarantineDir).create(recursive: true);
      final id = DateTime.now().microsecondsSinceEpoch.toString() + '-$completed';
      final destination = p.join(quarantineDir, id);
      final record = await db.insert('quarantine', {'original': item.path, 'stored': destination, 'bytes': stat.size, 'sha256': hash, 'modified': stat.modified.toIso8601String(), 'created': DateTime.now().toIso8601String(), 'state': 'moving'});
      try {
        await _copyExclusive(source, File(destination));
        if (await digest(File(destination)) != hash) throw FileSystemException('Integrity verification failed', destination);
        // Recheck source content immediately before deletion to catch concurrent changes.
        if (await digest(source) != hash) throw FileSystemException('Source changed during quarantine; original was retained', item.path);
        // Only delete the source after verified copy. If deletion fails, retain
        // both copies and mark operation interrupted for explicit recovery.
        await source.delete();
        await db.update('quarantine', {'state':'quarantined'}, where:'id = ?', whereArgs:[record]);
        completed++;
      } catch (_) {
        await db.update('quarantine', {'state':'interrupted'}, where:'id = ?', whereArgs:[record]);
        rethrow;
      }
    }
    return completed;
  }

  Future<void> restore(int id) async {
    final rows = await db.query('quarantine', where:'id = ? AND state = ?', whereArgs:[id,'quarantined']);
    if (rows.isEmpty) throw StateError('Quarantine entry is unavailable.');
    final row = rows.single; final original = row['original'] as String; final stored = row['stored'] as String; final expected = row['sha256'] as String;
    await _assertManagedPath(stored);
    if (await FileSystemEntity.type(original, followLinks:false) != FileSystemEntityType.notFound) throw StateError('Restore conflict: destination already exists; no file was overwritten.');
    final dest = File(original); await dest.parent.create(recursive:true);
    await db.update('quarantine', {'state':'restoring'}, where:'id = ?', whereArgs:[id]);
    try {
      await _copyExclusive(File(stored), dest);
      if (await digest(dest) != expected) { await dest.delete(); throw FileSystemException('Restored file failed integrity check', original); }
      await dest.setLastModified(DateTime.parse(row['modified'] as String));
      await File(stored).delete();
      await db.update('quarantine', {'state':'restored'}, where:'id = ?', whereArgs:[id]);
    } catch (_) {
      await db.update('quarantine', {'state':'restore_interrupted'}, where:'id = ?', whereArgs:[id]);
      rethrow;
    }
  }

  Future<void> permanentlyRemove(int id, {required bool confirmed}) async {
    if (!confirmed) throw StateError('Explicit permanent-removal confirmation is required.');
    final rows = await db.query('quarantine', where:'id = ? AND state = ?', whereArgs:[id,'quarantined']);
    if (rows.isEmpty) throw StateError('Quarantine entry is unavailable.');
    final row = rows.single;
    final stored = File(row['stored'] as String);
    await _assertManagedPath(stored.path);
    if (await FileSystemEntity.type(stored.path, followLinks:false) != FileSystemEntityType.file) throw StateError('Quarantined file is unavailable.');
    if (await digest(stored) != row['sha256']) throw StateError('Quarantined file failed integrity verification; it was not removed.');
    await stored.delete();
    await db.update('quarantine', {'state':'removed'}, where:'id = ?', whereArgs:[id]);
  }
}
