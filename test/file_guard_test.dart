import 'dart:io';
import 'package:cleansweep/file_guard.dart';
import 'package:cleansweep/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('local paths reject traversal, streams, device names and aliases', () {
    expect(localWindowsPath(r'C:\Local Files\a.tmp'), isTrue);
    for (final path in [
      r'C:\temp\a.tmp:stream',
      r'C:\..\private',
      r'C:\temp\con.tmp',
      r'C:\tmp.\sample',
      r'\\host\share\file',
      r'C:\PROGRA~1\temp\x.tmp'
    ]) {
      expect(localWindowsPath(path), isFalse, reason: path);
    }
  });
  test('a changed hash or failed last guard retains the exact file', () async {
    final temp = await Directory(expandedDirectory(Directory.systemTemp.path))
        .createTemp('cs-check-');
    addTearDown(() => temp.delete(recursive: true));
    final f = await File(p.join(temp.path, 'sample.tmp')).writeAsString('abc');
    final hash = await digest(f);
    expect(hash,
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    await expectLater(
        removeVerified(f, 'invalid', () async {}), throwsStateError);
    await expectLater(
        removeVerified(f, hash, () async => throw StateError('blocked')),
        throwsStateError);
    expect(await f.readAsString(), 'abc');
    await removeVerified(f, hash, () async {});
    expect(await f.exists(), isFalse);
  });
  test(
      'Windows exclusive copy rejects conflicts; locked source cannot be removed',
      () async {
    final temp = await Directory(expandedDirectory(Directory.systemTemp.path))
        .createTemp('cs-win-');
    addTearDown(() => temp.delete(recursive: true));
    final f =
        await File(p.join(temp.path, 'sample.tmp')).writeAsString('synthetic');
    final copy = File(p.join(temp.path, 'copy'));
    await copyWindows(f.path, copy.path);
    await expectLater(
        copyWindows(f.path, copy.path), throwsA(isA<FileSystemException>()));
    final hash = await digest(copy);
    final handle = await f.open();
    try {
      await expectLater(removeVerified(f, hash, () async {}),
          throwsA(isA<FileSystemException>()));
    } finally {
      await handle.close();
    }
    expect(await digest(f), hash);
  }, skip: !Platform.isWindows);
}
