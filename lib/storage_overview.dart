import 'file_guard.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// A single mounted/accessibly reported storage volume. Unknown capacity fields
/// remain null; values are never inferred from scanned file totals.
class StorageVolume {
  const StorageVolume({
    required this.name,
    required this.identifier,
    this.totalBytes,
    this.availableBytes,
    this.fileSystem,
    this.error,
  });

  final String name;
  final String identifier;
  final int? totalBytes;
  final int? availableBytes;
  final String? fileSystem;
  final String? error;

  bool get capacityAvailable =>
      totalBytes != null && availableBytes != null && totalBytes! > 0;
  int? get usedBytes =>
      capacityAvailable ? totalBytes! - availableBytes! : null;
  int? get usagePercent => capacityAvailable
      ? ((usedBytes! / totalBytes!) * 100).round().clamp(0, 100).toInt()
      : null;

  static StorageVolume fromCapacity({
    required String name,
    required String identifier,
    required int? totalBytes,
    required int? availableBytes,
    String? fileSystem,
  }) {
    final invalid = totalBytes == null ||
        availableBytes == null ||
        totalBytes < 0 ||
        availableBytes < 0 ||
        availableBytes > totalBytes;
    return StorageVolume(
      name: name,
      identifier: identifier,
      totalBytes: invalid ? null : totalBytes,
      availableBytes: invalid ? null : availableBytes,
      fileSystem: fileSystem,
      error: invalid ? 'Capacity information unavailable or invalid' : null,
    );
  }
}

class StorageOverview {
  const StorageOverview({
    required this.volumes,
    required this.platform,
    this.message,
  });

  final List<StorageVolume> volumes;
  final String platform;
  final String? message;

  int get reportedVolumes => volumes.length;
  int get totalBytes => volumes.fold(0, (sum, v) => sum + (v.totalBytes ?? 0));
  int get usedBytes => volumes.fold(0, (sum, v) => sum + (v.usedBytes ?? 0));
  int get availableBytes =>
      volumes.fold(0, (sum, v) => sum + (v.availableBytes ?? 0));

  bool get hasCapacity => volumes.any((v) => v.capacityAvailable);
}

abstract interface class StorageInformationSource {
  Future<StorageOverview> load();
}

/// Read-only operating-system queries for desktop platforms and a method
/// channel for mobile capacity APIs. No directory traversal is performed.
class PlatformStorageInformationSource implements StorageInformationSource {
  PlatformStorageInformationSource({
    Future<ProcessResult> Function(String, List<String>)? runProcess,
    MethodChannel? channel,
    String? platform,
  })  : _runProcess = runProcess ?? Process.run,
        _channel = channel ?? const MethodChannel('cleansweep/storage_info'),
        _platform = platform ?? Platform.operatingSystem;

  final Future<ProcessResult> Function(String, List<String>) _runProcess;
  final MethodChannel _channel;
  final String _platform;

  @override
  Future<StorageOverview> load() async {
    if (_platform == 'windows') return _windows();
    if (_platform == 'linux') return _unix(linux: true);
    if (_platform == 'macos') return _unix(linux: false);
    if (_platform == 'android' || _platform == 'ios') return _mobile();
    return StorageOverview(
      volumes: const [],
      platform: _platform,
      message: 'Storage capacity is unsupported on this platform.',
    );
  }

  Future<StorageOverview> _mobile() async {
    try {
      final raw = await _channel.invokeListMethod<Object?>('listVolumes');
      if (raw == null) {
        return StorageOverview(
          volumes: const [],
          platform: _platform,
          message: 'The platform did not report storage capacity.',
        );
      }
      final items = raw.whereType<Map>().map((row) {
        final item = Map<String, Object?>.from(row);
        return StorageVolume.fromCapacity(
          name: item['name'] as String? ?? 'Accessible device storage',
          identifier: item['identifier'] as String? ?? 'device',
          totalBytes: _asInt(item['totalBytes']),
          availableBytes: _asInt(item['availableBytes']),
          fileSystem: item['fileSystem'] as String?,
        );
      }).toList();
      return StorageOverview(
        volumes: items,
        platform: _platform,
        message: items.isEmpty
            ? 'No app-accessible storage volumes were reported.'
            : null,
      );
    } on MissingPluginException {
      return StorageOverview(
        volumes: const [],
        platform: _platform,
        message: 'The native storage provider is not installed for this build.',
      );
    } on PlatformException catch (e) {
      return StorageOverview(
        volumes: const [],
        platform: _platform,
        message: 'Storage capacity is unavailable: ${e.message ?? e.code}',
      );
    }
  }

  Future<StorageOverview> _windows() async {
    const script =
        r'''$ErrorActionPreference='Stop'; Get-Volume | Where-Object { $_.DriveLetter -or $_.Path } | Select-Object @{n='name';e={if ($_.FileSystemLabel) {$_.FileSystemLabel} elseif ($_.DriveLetter) {"$($_.DriveLetter):"} else {$_.Path}}}, @{n='identifier';e={if ($_.DriveLetter) {"$($_.DriveLetter):"} else {$_.Path}}}, @{n='totalBytes';e={$_.Size}}, @{n='availableBytes';e={$_.SizeRemaining}}, @{n='fileSystem';e={$_.FileSystemType}} | ConvertTo-Json -Compress''';
    try {
      final result = await _runProcess(
          windowsTool(r'System32\WindowsPowerShell\v1.0\powershell.exe'), [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        script,
      ]);
      if (result.exitCode != 0) {
        return _failed('Windows', _processError(result));
      }
      final volumes = parseWindowsJson(result.stdout as String);
      return StorageOverview(
        volumes: volumes,
        platform: 'Windows',
        message:
            volumes.isEmpty ? 'No accessible volumes were reported.' : null,
      );
    } on FormatException {
      return _failed('Windows', 'The operating system returned invalid data.');
    } on ProcessException catch (e) {
      return _failed('Windows', e.message);
    }
  }

  Future<StorageOverview> _unix({required bool linux}) async {
    try {
      final args = linux ? ['-PkT'] : ['-Pk'];
      final result = await _runProcess('/bin/df', args);
      final volumes = parseDfOutput(result.stdout as String, linux: linux);
      if (result.exitCode != 0 && volumes.isEmpty) {
        return _failed(linux ? 'Linux' : 'macOS', _processError(result));
      }
      return StorageOverview(
        volumes: volumes,
        platform: linux ? 'Linux' : 'macOS',
        message: result.exitCode != 0
            ? 'Some mounted filesystems could not be queried: ${_processError(result)}'
            : volumes.isEmpty
                ? 'No mounted filesystems were reported.'
                : null,
      );
    } on ProcessException catch (e) {
      return _failed(linux ? 'Linux' : 'macOS', e.message);
    }
  }

  static List<StorageVolume> parseWindowsJson(String source) {
    final decoded = jsonDecode(source);
    final rows = decoded is List ? decoded : [decoded];
    return rows.whereType<Map>().map((row) {
      final item = Map<String, Object?>.from(row);
      return StorageVolume.fromCapacity(
        name: item['name']?.toString() ?? 'Unnamed volume',
        identifier: item['identifier']?.toString() ?? 'unknown',
        totalBytes: _asInt(item['totalBytes']),
        availableBytes: _asInt(item['availableBytes']),
        fileSystem: _knownString(item['fileSystem']),
      );
    }).toList();
  }

  static List<StorageVolume> parseDfOutput(
    String source, {
    required bool linux,
  }) {
    final lines = source.trim().split('\n');
    if (lines.length < 2) return const [];
    final volumes = <StorageVolume>[];
    for (final line in lines.skip(1)) {
      final fields = line.trim().split(RegExp(r'\s+'));
      final minimum = linux ? 7 : 6;
      if (fields.length < minimum) continue;
      final offset = linux ? 2 : 1;
      final totalBlocks = int.tryParse(fields[offset]);
      final availableBlocks = int.tryParse(fields[offset + 2]);
      final mount = fields.skip(offset + 4).join(' ');
      if (mount.isEmpty) continue;
      volumes.add(
        StorageVolume.fromCapacity(
          name: mount,
          identifier: mount,
          totalBytes: totalBlocks == null ? null : totalBlocks * 1024,
          availableBytes:
              availableBlocks == null ? null : availableBlocks * 1024,
          fileSystem: linux ? _knownString(fields[1]) : null,
        ),
      );
    }
    return volumes;
  }

  static StorageOverview _failed(String platform, String reason) =>
      StorageOverview(
        volumes: const [],
        platform: platform,
        message: 'Storage information is unavailable: $reason',
      );

  static String _processError(ProcessResult result) {
    final stderr = result.stderr.toString().trim();
    return stderr.isEmpty
        ? 'system query exited with ${result.exitCode}'
        : stderr;
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num && value.isFinite && value == value.roundToDouble()) {
      return value.toInt();
    }
    return int.tryParse(value?.toString() ?? '');
  }

  static String? _knownString(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty || text.toLowerCase() == 'unknown'
        ? null
        : text;
  }
}
