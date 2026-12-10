import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cleansweep/storage_overview.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('StorageVolume capacity validation', () {
    test('calculates used capacity and rounds percentage to nearest integer',
        () {
      final volume = StorageVolume.fromCapacity(
        name: 'Synthetic disk',
        identifier: 'synthetic-1',
        totalBytes: 3,
        availableBytes: 1,
        fileSystem: 'testfs',
      );
      expect(volume.usedBytes, 2);
      expect(volume.usagePercent, 67);
      expect(volume.fileSystem, 'testfs');
    });

    test('zero capacity is valid but has no usage percentage', () {
      final volume = StorageVolume.fromCapacity(
        name: 'Zero disk',
        identifier: 'zero',
        totalBytes: 0,
        availableBytes: 0,
      );
      expect(volume.error, isNull);
      expect(volume.capacityAvailable, isFalse);
      expect(volume.usedBytes, isNull);
      expect(volume.usagePercent, isNull);
    });

    test('negative and out-of-range capacity responses are unavailable', () {
      for (final pair in [(10, 11), (-1, 0), (10, -1), (null, 0)]) {
        final volume = StorageVolume.fromCapacity(
          name: 'Invalid disk',
          identifier: 'invalid',
          totalBytes: pair.$1,
          availableBytes: pair.$2,
        );
        expect(volume.capacityAvailable, isFalse);
        expect(volume.error, isNotNull);
        expect(volume.usagePercent, isNull);
      }
    });
  });

  group('desktop response parsing', () {
    test('parses multiple Windows volumes without inventing filesystem data',
        () {
      final volumes = PlatformStorageInformationSource.parseWindowsJson('''[
        {"name":"System","identifier":"C:","totalBytes":1000,"availableBytes":250,"fileSystem":"NTFS"},
        {"name":"Removable","identifier":"E:","totalBytes":500,"availableBytes":500,"fileSystem":null}
      ]''');
      expect(volumes, hasLength(2));
      expect(volumes.first.usagePercent, 75);
      expect(volumes.first.fileSystem, 'NTFS');
      expect(volumes.last.usagePercent, 0);
      expect(volumes.last.fileSystem, isNull);
    });

    test(
        'empty and malformed mounted-filesystem responses do not invent volumes',
        () {
      expect(
        PlatformStorageInformationSource.parseDfOutput('', linux: true),
        isEmpty,
      );
      expect(
        PlatformStorageInformationSource.parseDfOutput(
          'Filesystem Type 1024-blocks Used Available Use% Mounted on\nmalformed',
          linux: true,
        ),
        isEmpty,
      );
    });

    test('parses multiple Linux mounts with reported filesystem types', () {
      const output =
          '''Filesystem Type 1024-blocks Used Available Use% Mounted on
/dev/sda1 ext4 1000 250 750 25% /
/dev/sdb1 vfat 500 100 400 20% /media/test''';
      final volumes = PlatformStorageInformationSource.parseDfOutput(
        output,
        linux: true,
      );
      expect(volumes, hasLength(2));
      expect(volumes.first.totalBytes, 1024000);
      expect(volumes.first.availableBytes, 768000);
      expect(volumes.first.fileSystem, 'ext4');
      expect(volumes.last.name, '/media/test');
    });

    test('macOS parser leaves unavailable filesystem type unset', () {
      const output =
          '''Filesystem 1024-blocks Used Available Capacity Mounted on
/dev/disk1 1000 700 300 70% /Volumes/Example''';
      final volume = PlatformStorageInformationSource.parseDfOutput(
        output,
        linux: false,
      ).single;
      expect(volume.usedBytes, 716800);
      expect(volume.fileSystem, isNull);
    });

    test('permission and disconnected-system command failures are explicit',
        () async {
      final denied = PlatformStorageInformationSource(
        platform: 'linux',
        runProcess: (executable, arguments) async =>
            ProcessResult(1, 1, '', 'Permission denied'),
      );
      final unavailable = await denied.load();
      expect(unavailable.volumes, isEmpty);
      expect(unavailable.message, contains('Permission denied'));

      final disconnected = PlatformStorageInformationSource(
        platform: 'windows',
        runProcess: (executable, arguments) async =>
            ProcessResult(1, 1, '', 'Device not ready'),
      );
      final missing = await disconnected.load();
      expect(missing.volumes, isEmpty);
      expect(missing.message, contains('Device not ready'));
    });
  });

  test('unsupported platform reports an explicit state', () async {
    final result = await PlatformStorageInformationSource(
      platform: 'fuchsia',
    ).load();
    expect(result.volumes, isEmpty);
    expect(result.message, contains('unsupported'));
  });

  test('Android adapter uses only the native app-accessible capacity response',
      () async {
    const channel = MethodChannel('cleansweep/storage_info');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'listVolumes');
      return [
        {
          'name': 'App-accessible test storage',
          'identifier': 'synthetic-mobile-volume',
          'totalBytes': 100,
          'availableBytes': 40,
          'fileSystem': 'Android accessible volume',
        },
      ];
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final result = await PlatformStorageInformationSource(
      platform: 'android',
      channel: channel,
    ).load();
    expect(result.volumes, hasLength(1));
    expect(result.volumes.single.usedBytes, 60);
    expect(result.volumes.single.usagePercent, 60);
  });

  test(
      'mobile platform permission failures return unavailable without throwing',
      () async {
    const channel = MethodChannel('cleansweep/storage_info');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'permission_denied');
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final result = await PlatformStorageInformationSource(
      platform: 'ios',
      channel: channel,
    ).load();
    expect(result.volumes, isEmpty);
    expect(result.message, contains('permission_denied'));
  });
}
