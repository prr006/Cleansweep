import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:cleansweep/cleanup_discovery.dart';
import 'package:cleansweep/core.dart';

void main() {
  test('detects only files in discovered pip cache and calculates exact bytes',
      () async {
    final temp = await Directory.systemTemp.createTemp('cs-discovery-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = Directory('${temp.path}/AppData/Local/pip/Cache');
    await cache.create(recursive: true);
    await File('${cache.path}/cache-entry').writeAsBytes(List.filled(17, 1));
    await File('${temp.path}/AppData/Local/pip/not-cache.txt')
        .writeAsString('x');
    final found = await CleanupDiscovery(environment: {
      'USERPROFILE': temp.path,
      'LOCALAPPDATA': '${temp.path}/AppData/Local',
      'APPDATA': '${temp.path}/AppData/Roaming',
    }, isProcessRunning: (_) async => false).discover(windowsOnly: false);
    expect(found, hasLength(1));
    expect(found.single.bytes, 17);
    expect(found.single.application, 'Python');
    expect(found.single.classification, Safety.green);
  });

  test('browser cache candidates are review-only while process is running',
      () async {
    final temp = await Directory.systemTemp.createTemp('cs-browser-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = Directory(
      '${temp.path}/Chrome/Google/Chrome/User Data/Default/Cache',
    );
    await cache.create(recursive: true);
    await File('${cache.path}/entry').writeAsBytes([1, 2, 3]);
    final found = await CleanupDiscovery(environment: {
      'USERPROFILE': temp.path,
      'LOCALAPPDATA': '${temp.path}/Chrome',
      'APPDATA': '${temp.path}/Roaming',
    }, isProcessRunning: (_) async => true).discover(windowsOnly: false);
    final chrome =
        found.where((f) => f.application == 'Google Chrome').toList();
    expect(chrome, hasLength(1));
    expect(chrome.single.classification, Safety.yellow);
    expect(chrome.single.safeNow, isFalse);
    expect(chrome.single.reason, contains('will not terminate'));
  });

  test('missing known locations return an empty result', () async {
    final temp = await Directory.systemTemp.createTemp('cs-empty-');
    addTearDown(() => temp.delete(recursive: true));
    final found =
        await CleanupDiscovery(environment: {'USERPROFILE': temp.path})
            .discover(windowsOnly: false);
    expect(found, isEmpty);
  });
}
