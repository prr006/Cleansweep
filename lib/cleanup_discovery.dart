import 'dart:io';
import 'package:path/path.dart' as p;
import 'core.dart';

/// Conservative Windows cache discovery. It reports only regular files under
/// explicitly documented cache roots, never deletes directories, and refuses
/// browser cache candidates while the owning browser process is running.
/// Candidates remain subject to the existing preview + quarantine workflow.
class CleanupDiscovery {
  CleanupDiscovery({
    Map<String, String>? environment,
    Future<bool> Function(String processName)? isProcessRunning,
  })  : _environment = environment ?? Platform.environment,
        _isProcessRunning = isProcessRunning ?? _windowsProcessRunning;

  final Map<String, String> _environment;
  final Future<bool> Function(String processName) _isProcessRunning;

  static Future<bool> _windowsProcessRunning(String name) async {
    if (!Platform.isWindows) return false;
    try {
      final result = await Process.run('tasklist', ['/FI', 'IMAGENAME eq $name']);
      if (result.exitCode != 0) return true;
      final output = result.stdout.toString().toLowerCase();
      if (output.contains(name.toLowerCase())) return true;
      if (output.contains('no tasks are running') ||
          output.contains('no task is running')) return false;
      return true;
    } on ProcessException {
      // Fail closed: callers treat an unobservable process as running.
      return true;
    }
  }

  Future<List<CleanupFinding>> discover({bool windowsOnly = true}) async {
    if (windowsOnly && !Platform.isWindows) return const [];
    final home = _environment['USERPROFILE'] ?? _environment['HOME'];
    if (home == null || home.isEmpty) return const [];
    final local = _environment['LOCALAPPDATA'] ?? p.join(home, 'AppData', 'Local');
    final roaming = _environment['APPDATA'] ?? p.join(home, 'AppData', 'Roaming');
    final roots = <_CacheRoot>[
      _CacheRoot('Python pip', p.join(local, 'pip', 'Cache'), 'Python', 'Verified pip HTTP/wheel cache location; environments and projects are excluded.'),
      _CacheRoot('Conda packages', p.join(home, 'miniconda3', 'pkgs'), 'Conda', 'Package cache location only; environments are excluded.'),
      _CacheRoot('Gradle cache', p.join(home, '.gradle', 'caches'), 'Android / Gradle', 'Gradle cache tree; SDKs, projects, and build outputs outside this path are excluded.'),
      _CacheRoot('npm cache', p.join(local, 'npm-cache'), 'Node.js / npm', 'npm cache location; node_modules and projects are excluded.'),
      _CacheRoot('VS Code cache', p.join(roaming, 'Code', 'Cache'), 'Visual Studio Code', 'Dedicated cache location; settings, extensions, and user data are excluded.'),
      _CacheRoot('Chrome cache', p.join(local, 'Google', 'Chrome', 'User Data'), 'Google Chrome', 'Only profile Cache/Code Cache/GPUCache descendants are considered.'),
      _CacheRoot('Edge cache', p.join(local, 'Microsoft', 'Edge', 'User Data'), 'Microsoft Edge', 'Only profile Cache/Code Cache/GPUCache descendants are considered.'),
      _CacheRoot('Brave cache', p.join(local, 'BraveSoftware', 'Brave-Browser', 'User Data'), 'Brave', 'Only profile Cache/Code Cache/GPUCache descendants are considered.'),
      _CacheRoot('Firefox cache', p.join(local, 'Mozilla', 'Firefox', 'Profiles'), 'Mozilla Firefox', 'Only cache2 descendants are considered.'),
      _CacheRoot('Steam shader cache', p.join(_environment['PROGRAMFILES(X86)'] ?? r'C:\Program Files (x86)', 'Steam', 'steamapps', 'shadercache'), 'Steam', 'Launcher shader cache location; games and user content are excluded.'),
      _CacheRoot('Epic web cache', p.join(local, 'EpicGamesLauncher', 'Saved', 'webcache'), 'Epic Games Launcher', 'Launcher web cache location only.'),
      _CacheRoot('Ubisoft cache', p.join(local, 'Ubisoft Game Launcher', 'cache'), 'Ubisoft Connect', 'Launcher cache location only.'),
      _CacheRoot('EA cache', p.join(local, 'Electronic Arts', 'EA Desktop', 'Cache'), 'EA app', 'Launcher cache location only.'),
    ];
    final findings = <CleanupFinding>[];
    for (final root in roots) {
      final exists = await Directory(root.path).exists();
      if (!exists) continue;
      final browser = root.application == 'Google Chrome' || root.application == 'Microsoft Edge' || root.application == 'Brave' || root.application == 'Mozilla Firefox';
      var running = false;
      if (browser) {
        try {
          running = await _isProcessRunning(_processFor(root.application));
        } catch (_) {
          running = true; // Detection failures must never authorize cleanup.
        }
      }
      final effective = browser ? _browserCacheSubpaths(root) : [root.path];
      for (final path in effective) {
        await _collect(path, root, findings, browserRunning: running);
      }
    }
    findings.sort((a, b) => b.bytes.compareTo(a.bytes));
    return findings;
  }

  String _processFor(String app) => switch (app) {
        'Google Chrome' => 'chrome.exe',
        'Microsoft Edge' => 'msedge.exe',
        'Brave' => 'brave.exe',
        _ => 'firefox.exe',
      };

  List<String> _browserCacheSubpaths(_CacheRoot root) {
    final out = <String>[];
    try {
      for (final entity in Directory(root.path).listSync(followLinks: false)) {
        if (entity is! Directory || FileSystemEntity.isLinkSync(entity.path)) continue;
        final profile = p.basename(entity.path);
        if (root.application == 'Mozilla Firefox') {
          // Firefox profile names are generated (for example, x7k2.default-release).
          out.add(p.join(entity.path, 'cache2'));
          continue;
        }
        if (profile != 'Default' && !profile.startsWith('Profile ')) continue;
        for (final name in ['Cache', 'Code Cache', 'GPUCache']) {
          out.add(p.join(entity.path, name));
        }
      }
    } on FileSystemException {/* inaccessible profiles are skipped */}
    return out;
  }

  Future<void> _collect(String path, _CacheRoot root, List<CleanupFinding> out,
      {required bool browserRunning}) async {
    final directory = Directory(path);
    try {
      if (await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.directory) return;
      await for (final entity in directory.list(recursive: true, followLinks: false)) {
        if (entity is! File || await FileSystemEntity.type(entity.path, followLinks: false) != FileSystemEntityType.file) continue;
        final file = File(entity.path);
        try {
          final stat = await file.stat();
          out.add(CleanupFinding(path: file.path, bytes: stat.size,
            application: root.application, category: root.label,
            classification: browserRunning ? Safety.yellow : Safety.green,
            safeNow: !browserRunning,
            reason: browserRunning ? 'Browser is running; close it before cleanup. CleanSweep will not terminate it.' : root.reason));
        } on FileSystemException {/* transient or inaccessible file: omitted */}
      }
    } on FileSystemException {/* missing/inaccessible roots are non-fatal */}
  }
}

class CleanupFinding {
  const CleanupFinding({required this.path, required this.bytes, required this.application,
    required this.category, required this.classification, required this.safeNow, required this.reason});
  final String path;
  final int bytes;
  final String application;
  final String category;
  final Safety classification;
  final bool safeNow;
  final String reason;
}

class _CacheRoot {
  const _CacheRoot(this.label, this.path, this.application, this.reason);
  final String label, path, application, reason;
}
