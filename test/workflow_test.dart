import 'dart:io';
import 'package:cleansweep/windows_apps.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cleansweep/core.dart';
import 'package:cleansweep/cleanup_discovery.dart';
import 'package:cleansweep/safe_operations.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;
  late Database db;
  late String location;
  late SafeOperations ops;
  setUp(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    temp = await Directory.systemTemp.createTemp('cs-check-');
    location = p.join(temp.path, 'data.sqlite');
    db = await SafeOperations.openDatabase(databasePath: location);
    ops = SafeOperations(db, temp.path,
        quarantineDirectory: p.join(temp.path, 'quarantine'));
  });
  tearDown(() async {
    await db.close();
    await temp.delete(recursive: true);
  });
  Future<File> make(String name) async {
    final file = File(p.join(temp.path, p.normalize(name)));
    await file.parent.create(recursive: true);
    return file.writeAsString('abc');
  }

  test('download, credentials and project exclusions override temp suffixes',
      () {
    for (final path in [
      r'C:\Users\x\Downloads\cache\thing.tmp',
      r'C:\work\src\temp\a.tmp',
      r'C:\Users\x\AppData\Local\Google\Chrome\User Data\Default\Cache\a.tmp',
      r'C:\temp\report.pdf.tmp',
      r'C:\Windows\system32\temp\x.tmp'
    ]) {
      expect(SafetyEngine.classify(path, DateTime(2000)), isNot(Safety.green));
    }
  });
  test(
      'preview deduplicates selection, omits protected and review-only entries and saves immutable snapshot',
      () async {
    final a = await make('.cache/a.tmp');
    final b = await make('.cache/b.tmp');
    await make('.cache/lecture.pdf');
    final scan = await Scanner.scan(a.parent.path);
    final selection = scan.files.map((f) => f.path).toSet();
    final preview = CleanupPreview(
        [...scan.files, ...scan.files], selection, (v) => v == b.path);
    selection.clear();
    expect(preview.bytes, 3);
    expect(preview.items.single.path, a.path);
    await ops.saveScan(scan);
    await ops.quarantine(preview.items, confirmed: true);
    final id = (await ops.quarantineEntries()).single['id'] as int;
    await ops.protectPath(a.path);
    await expectLater(
        ops.permanentlyRemove(id, confirmed: true), throwsStateError);
    await ops.removeProtection(a.path);
    await ops.restore(id);
    await db.close();
    db = await SafeOperations.openDatabase(databasePath: location);
    expect(await db.query('snapshots'), hasLength(3));
    expect((await db.query('cleanup_history')).map((r) => r['result']),
        containsAll(['moving', 'quarantined', 'restoring', 'restored']));
    await SafeOperations(db, temp.path).clearScanHistory();
    expect(await db.query('snapshots'), isEmpty);
    expect(await a.exists(), isTrue);
  });
  test('a rule added during the copy prevents source removal', () async {
    final f = await make('.cache/example.tmp');
    final scan = await Scanner.scan(f.parent.path);
    final guarded = SafeOperations(db, temp.path,
        quarantineDirectory: p.join(temp.path, 'quarantine'),
        afterCopyForTesting: (source) => ops.protectPath(source.path));
    await expectLater(
        guarded.quarantine(scan.files, confirmed: true), throwsStateError);
    expect(await f.exists(), isTrue);
  });
  test('owner restart and failed process query close the cache gate', () async {
    const profile = 'Google/Chrome/User Data/Default';
    await make('$profile/Cache/Cache_Data/1234567890abcdef_0');
    await make('$profile/Cookies');
    await make('$profile/Cache/session.json');
    var active = false;
    final discovery = CleanupDiscovery(
        environment: {'USERPROFILE': temp.path, 'LOCALAPPDATA': temp.path},
        isProcessRunning: (_) async {
          if (active) throw const ProcessException('blocked', []);
          return false;
        });
    final found =
        await discovery.discover(area: Area.browser, windowsOnly: false);
    expect(found, hasLength(2));
    final entry = found.singleWhere((f) => f.safeNow);
    active = true;
    await expectLater(entry.recheck(), throwsStateError);
    expect(
        (await discovery.discover(area: Area.browser, windowsOnly: false))
            .any((f) => f.safeNow),
        isFalse);
  });
  test(
      'same size is not equality, repeated rows do not count; cancellation interrupts hashing',
      () async {
    final a = await make('hash/a');
    await (await make('hash/b')).writeAsString('xyz');
    final files = (await Scanner.scan(a.parent.path)).files;
    expect(await findDuplicates([...files, ...files]), isEmpty);
    await expectLater(
        digest(a, cancelled: () => true), throwsA(isA<ScanCancelled>()));
  });
  test(
      'discovery respects redirected roots, temp age, layouts and leftover status',
      () async {
    final old = await make('local/Temp/scratch.tmp');
    await old.setLastModified(DateTime(2000));
    await make('local/Temp/today.tmp');
    await make('local/Temp/PAN_card.tmp');
    await make('local/Microsoft/Windows/Explorer/thumbcache_32.db');
    await make('local/Microsoft/Windows/Explorer/iconcache_32.db');
    await make(
        'gradle/caches/modules-2/files-2.1/org.example/demo/1.0/${'a' * 40}/demo.aar');
    await make('npm/_cacache/content-v2/sha512/ab/cd/${'f' * 124}');
    await make(
        'launcher/steamapps/shadercache/150/shader/0123456789abcdef.bin');
    await make('launcher/steamapps/common/Game/saves/data.bin');
    final discover = CleanupDiscovery(environment: {
      'USERPROFILE': temp.path,
      'LOCALAPPDATA': p.join(temp.path, 'local'),
      'GRADLE_USER_HOME': p.join(temp.path, 'gradle'),
      'NPM_CONFIG_CACHE': p.join(temp.path, 'npm')
    }, isProcessRunning: (_) async => false);
    final installed = WindowsApps(
        'Android Studio\nNode.js\nSteam', p.join(temp.path, 'launcher'));
    final found =
        await discover.discover(windowsOnly: false, installations: installed);
    expect(found, hasLength(7));
    expect(
        found.where((f) => f.safeNow).map((f) => f.name),
        unorderedEquals(
            ['scratch.tmp', 'demo.aar', 'f' * 124, '0123456789abcdef.bin']));
    final leftovers = await discover.discover(
        windowsOnly: false,
        area: Area.development,
        installations: WindowsApps('Other', null));
    expect(leftovers, hasLength(2));
    expect(leftovers.every((f) => !f.safeNow && f.reason.contains('leftover')),
        isTrue);
  });
  test('temporary suffix cannot override a development project marker',
      () async {
    await make('repo/.git/HEAD');
    final f = await make('repo/.cache/sample.tmp');
    final scan = await Scanner.scan(f.parent.path);
    await expectLater(
        ops.quarantine(scan.files, confirmed: true), throwsStateError);
    expect(await f.exists(), isTrue);
  });
  test(
      'v3 summaries and manual rules survive v4 upgrade without invented file snapshots',
      () async {
    await db.close();
    final legacy = p.join(temp.path, 'legacy.db');
    db = await SafeOperations.openDatabase(databasePath: legacy, version: 3);
    await db.insert('scans', {'root': 'fixture', 'files': 1});
    await SafeOperations(db, temp.path).protectPath(temp.path, directory: true);
    await db.close();
    db = await SafeOperations.openDatabase(databasePath: legacy);
    expect((await db.query('scans')).single['root'], 'fixture');
    expect((await db.query('protected_paths')).single['path'], temp.path);
    expect(await db.query('snapshots'), isEmpty);
  });
}
