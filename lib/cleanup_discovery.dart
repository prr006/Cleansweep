import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'core.dart';
import 'file_guard.dart';
import 'windows_apps.dart';

enum Area { temporary, browser, development, gaming }

typedef ProcessProbe = Future<bool> Function(String name);

class _CacheRoot {
  const _CacheRoot(this.area, this.label, this.path, this.application,
      this.process, this.pattern,
      {this.shallow = false});
  final Area area;
  final String label, path, application, process, pattern;
  final bool shallow;
}

/// A finding retains its exact discovery scope; generic scan records and
/// historical snapshots do not grant permission to operate on these caches.
final class CleanupFinding extends FoundFile {
  CleanupFinding._(this._root, this._probe, File file, FileStat stat,
      Safety safety, String reason)
      : super(file, stat.size, safety, _root.label, reason, stat.modified);
  final _CacheRoot _root;
  final ProcessProbe _probe;
  String get application => _root.application;
  int get bytes => size;
  Safety get classification => safety;
  bool get safeNow => safety == Safety.green;
  String get scope => _root.path;
  Future<void> recheck() async {
    if (!safeNow ||
        !p.isWithin(scope, path) ||
        !_eligible(_root, path, modified))
      throw StateError('Not a verified cache candidate');
    if (await _busy(_root, _probe))
      throw StateError('Close $application and scan again.');
  }
}

Future<bool> _busy(_CacheRoot root, ProcessProbe probe) async {
  try {
    for (final name in root.process.split('|').where((v) => v.isNotEmpty)) {
      if (await probe(name)) return true;
    }
    return false;
  } catch (_) {
    return true;
  }
}

bool _eligible(_CacheRoot root, String path, DateTime modified) {
  // Crash dump names include the process suffix, not an executable payload.
  final checkedPath = root.application == 'Windows Error Reporting'
      ? path.replaceFirst(
          RegExp(r'\.exe(?=\.\d+\.dmp$)', caseSensitive: false), '')
      : path;
  final safety =
      SafetyEngine.classify(checkedPath, modified, dedicatedCache: true);
  if (safety != Safety.unknown || root.pattern.isEmpty) return false;
  final relative = p.relative(path, from: root.path).replaceAll(r'\', '/');
  if (root.area == Area.temporary &&
      DateTime.now().difference(modified).inDays < 7) return false;
  return RegExp(root.pattern, caseSensitive: false).hasMatch(relative);
}

class CleanupDiscovery {
  CleanupDiscovery(
      {Map<String, String>? environment, ProcessProbe? isProcessRunning})
      : _environment = environment ?? Platform.environment,
        _probe = isProcessRunning ?? _windowsProcessRunning;
  final Map<String, String> _environment;
  final ProcessProbe _probe;
  static Future<bool> _windowsProcessRunning(String name) async {
    if (!Platform.isWindows) return false;
    // CSV avoids localized 'not running' messages. An empty or invalid
    // inventory is not proof of absence.
    final result = await Process.run(
        windowsTool(r'System32\tasklist.exe'), ['/FO', 'CSV', '/NH']);
    final lines = const LineSplitter()
        .convert(result.stdout.toString())
        .where((l) => l.trim().isNotEmpty);
    if (result.exitCode != 0 || lines.isEmpty) return true;
    return lines.any((line) =>
        !line.startsWith('"') ||
        line.toLowerCase().startsWith('"${name.toLowerCase()}"'));
  }

  static const _chromium =
      r'^(Cache_Data/)?([a-f0-9]{16}_[0-9]+|f_[a-f0-9]{6})$';
  static const _temp = r'^[a-z0-9_-]+\.(tmp|temp|dmp)$';
  Future<List<CleanupFinding>> discover(
      {bool windowsOnly = true,
      Area? area,
      WindowsApps? installations,
      bool Function()? cancelled,
      void Function(int)? onProgress,
      void Function(ScanIssue)? onIssue}) async {
    if (windowsOnly && !Platform.isWindows) return const [];
    final env = _environment;
    final home = env['USERPROFILE'] ?? env['HOME'];
    if (home == null || !p.isAbsolute(home)) return const [];
    final local = env['LOCALAPPDATA'] ?? p.join(home, 'AppData', 'Local');
    final roaming = env['APPDATA'] ?? p.join(home, 'AppData', 'Roaming');
    final win = env['SystemRoot'];
    final programs = env['PROGRAMFILES(X86)'];
    final steam = env['STEAM_PATH'] ?? installations?.steam;
    const dev = Area.development, game = Area.gaming, temp = Area.temporary;
    final roots = <_CacheRoot>[
      if (win != null)
        _CacheRoot(temp, 'Windows temporary', p.join(win, 'Temp'), 'Windows',
            '', _temp,
            shallow: true),
      for (final folder in {env['TEMP'], env['TMP'], p.join(local, 'Temp')}
          .whereType<String>())
        if (['temp', 'tmp'].contains(p.basename(folder).toLowerCase()))
          _CacheRoot(temp, 'User temporary', folder, 'User temp', '', _temp,
              shallow: true),
      _CacheRoot(
          temp,
          'Thumbnail cache',
          p.join(local, 'Microsoft', 'Windows', 'Explorer'),
          'Explorer',
          'explorer.exe',
          r'^thumbcache_[a-z0-9_]+\.db$',
          shallow: true),
      _CacheRoot(
          temp,
          'Application crash dumps',
          p.join(local, 'CrashDumps'),
          'Windows Error Reporting',
          'WerFault.exe',
          r'^[\w.-]+\.exe\.\d+\.dmp$',
          shallow: true),
      _CacheRoot(
          dev,
          'Python pip',
          env['PIP_CACHE_DIR'] ?? p.join(local, 'pip', 'Cache'),
          'Python',
          'python.exe|pip.exe',
          r'^(cache-[a-z0-9]{5,64}|http(-v2)?/([a-f0-9]/){5}[a-f0-9]{56}(\.body)?)$'),
      _CacheRoot(
          dev,
          'Conda packages',
          p.join(env['CONDA_ROOT'] ?? p.join(home, 'miniconda3'), 'pkgs'),
          'Conda',
          'conda.exe',
          r'^[\w.-]+\.(conda|tar\.bz2)$',
          shallow: true),
      _CacheRoot(
          dev,
          'Gradle cache',
          p.join(env['GRADLE_USER_HOME'] ?? p.join(home, '.gradle'), 'caches'),
          'Android / Gradle',
          'java.exe|javaw.exe|studio64.exe',
          r'^modules-2/files-2\.1/[\w.-]+/[\w.-]+/[\w.-]+/[a-f0-9]{40}/[\w.-]+\.(jar|aar)$'),
      _CacheRoot(
          dev,
          'npm cache',
          env['NPM_CONFIG_CACHE'] ?? p.join(local, 'npm-cache'),
          'Node.js / npm',
          'node.exe',
          r'^_cacache/content-v2/sha512/[a-f0-9]{2}/[a-f0-9]{2}/[a-f0-9]{124}$'),
      _CacheRoot(dev, 'VS Code cache', p.join(roaming, 'Code', 'Cache'),
          'Visual Studio Code', 'Code.exe', _chromium),
      if (programs != null || steam != null)
        _CacheRoot(
            game,
            'Steam shader cache',
            p.join(steam ?? p.join(programs!, 'Steam'), 'steamapps',
                'shadercache'),
            'Steam',
            'steam.exe|steamwebhelper.exe',
            r'^\d+/(?:[\w.-]+/)*[a-f0-9]{16,64}\.(bin|cache)$'),
      _CacheRoot(
          game,
          'Ubisoft cache',
          p.join(local, 'Ubisoft Game Launcher', 'cache'),
          'Ubisoft Connect',
          'UbisoftConnect.exe|upc.exe',
          _chromium),
      _CacheRoot(
          game,
          'EA cache',
          p.join(local, 'Electronic Arts', 'EA Desktop', 'Cache'),
          'EA app',
          'EADesktop.exe|EABackgroundService.exe',
          _chromium),
    ];
    bool stop() => cancelled?.call() ?? false;
    void issue(FileSystemException e) =>
        onIssue?.call(ScanIssue(e.path ?? '', e.message));
    Future<void> profiles(String path, String app, String process,
        {bool firefox = false, bool epic = false}) async {
      try {
        if (!await Directory(path).exists()) return;
        await checkComponents(path);
        await for (final entity in Directory(path).list(followLinks: false)) {
          if (stop()) return;
          if (entity is! Directory || isReparse(entity.path)) continue;
          final name = p.basename(entity.path);
          if (epic
              ? !RegExp(r'^webcache(_\d+)?$').hasMatch(name)
              : !firefox && !RegExp(r'^(Default|Profile \d+)$').hasMatch(name))
            continue;
          for (final leaf
              in firefox ? ['cache2'] : ['Cache', 'Code Cache', 'GPUCache']) {
            roots.add(_CacheRoot(
                epic ? game : Area.browser,
                '$app · $leaf',
                p.join(entity.path, leaf),
                app,
                process,
                firefox ? r'^entries/[a-f0-9]{40}$' : _chromium));
          }
        }
      } on FileSystemException catch (e) {
        issue(e);
      }
    }

    if (area == null || area == Area.browser) {
      await profiles(p.join(local, 'Google', 'Chrome', 'User Data'),
          'Google Chrome', 'chrome.exe');
      await profiles(p.join(local, 'Microsoft', 'Edge', 'User Data'),
          'Microsoft Edge', 'msedge.exe');
      await profiles(
          p.join(local, 'BraveSoftware', 'Brave-Browser', 'User Data'),
          'Brave',
          'brave.exe');
      await profiles(p.join(local, 'Mozilla', 'Firefox', 'Profiles'),
          'Mozilla Firefox', 'firefox.exe',
          firefox: true);
    }
    if (area == null || area == game)
      await profiles(p.join(local, 'EpicGamesLauncher', 'Saved'),
          'Epic Games Launcher', 'EpicGamesLauncher.exe|EpicWebHelper.exe',
          epic: true);
    final findings = <CleanupFinding>[];
    final seen = <String>{};
    final owners = <String, bool>{};
    for (final root in roots) {
      if (stop()) break;
      if (area != null && root.area != area ||
          !p.isAbsolute(root.path) ||
          !seen.add(p.canonicalize(root.path))) continue;
      try {
        if (!await Directory(root.path).exists()) continue;
        await checkComponents(root.path);
        final leftover =
            installations?.possibleLeftover(root.application) ?? false;
        final running = owners[root.process] ??= await _busy(root, _probe);
        final pending = [Directory(root.path)];
        while (pending.isNotEmpty && !stop()) {
          final dir = pending.removeLast();
          try {
            await for (final entity in dir.list(followLinks: false)) {
              if (stop()) break;
              try {
                if (entity is Link || isReparse(entity.path)) continue;
                if (entity is Directory && !root.shallow) pending.add(entity);
                if (entity is! File) continue;
                if (root.application == 'Explorer' &&
                    !p
                        .basename(entity.path)
                        .toLowerCase()
                        .startsWith('thumbcache_')) continue;
                final stat = await entity.stat();
                if (stat.type != FileSystemEntityType.file)
                  throw FileSystemException('File unavailable', entity.path);
                final ok = !leftover &&
                    !running &&
                    _eligible(root, entity.path, stat.modified);
                findings.add(CleanupFinding._(
                    root,
                    _probe,
                    entity,
                    stat,
                    ok ? Safety.green : Safety.yellow,
                    leftover
                        ? 'Possible leftover · no matching installation record. Review only; portable or unregistered applications may still use this data.'
                        : running
                            ? '${root.application} running or unknown. CleanSweep will not terminate processes.'
                            : ok
                                ? 'Recognized ${root.label} entry. Review before moving; cache data may need downloading again.'
                                : 'Review only: protected, recent or not a recognized disposable entry.'));
                if (findings.length % 100 == 0)
                  onProgress?.call(findings.length);
              } on FileSystemException catch (e) {
                issue(e);
              }
            }
          } on FileSystemException catch (e) {
            issue(e);
          }
        }
      } on FileSystemException catch (e) {
        issue(e);
      }
    }
    findings.sort((a, b) => b.size.compareTo(a.size));
    return findings;
  }
}

/// Shell owns Recycle Bin metadata. Never treat its $I/$R pairs as temp files.
Future<List<Map<String, dynamic>>> recycleInventory() async {
  final result = await Process.run(
      windowsTool(r'System32\WindowsPowerShell\v1.0\powershell.exe'),
      [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'''$ErrorActionPreference='Stop'; [Console]::OutputEncoding=[Text.Encoding]::UTF8; $bin=(New-Object -ComObject Shell.Application).Namespace(10); ConvertTo-Json -Compress -InputObject @($bin.Items() | ForEach-Object { @{name=$_.Name; folder=$_.ExtendedProperty('System.Recycle.DeletedFrom'); size=$_.ExtendedProperty('System.Size')} })'''
      ],
      stdoutEncoding: utf8);
  if (result.exitCode != 0)
    throw StateError('Windows Shell could not list the Recycle Bin');
  return (jsonDecode(result.stdout as String) as List)
      .cast<Map<String, dynamic>>();
}
