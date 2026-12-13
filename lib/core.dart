import 'dart:io';
import 'file_guard.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

enum Safety { green, yellow, red, unknown }

class FoundFile {
  FoundFile(
    this.file,
    this.size,
    this.safety,
    this.category,
    this.reason,
    this.modified,
  );
  final File file;
  final int size;
  final Safety safety;
  final String category;
  final String reason;
  final DateTime modified;
  String get path => file.path;
  String get name => p.basename(path);
}

class ScanResult {
  final List<FoundFile> files = [];
  final List<ScanIssue> issues = [];
  bool cancelled = false;
  int get errors => issues.length;
  int get total => files.fold(0, (a, f) => a + f.size);
}

class ScanIssue {
  const ScanIssue(this.path, this.message);
  final String path;
  final String message;
}

class ScanCancelled implements Exception {
  const ScanCancelled();
}

class SafetyEngine {
  // Deliberately conservative. Keyword matches protect but never establish a
  // file's identity; anything not confidently recognized remains UNKNOWN.
  static final _protected = RegExp(
    r'aadhaar|aadhar|pan.?card|passport|voter.?id|driving.?licen[cs]e|certificate|marksheet|memo|transcript|resume|\bcv\b|offer.?letter|experience.?letter|medical|legal|financial|degree|ssc|intermediate|internship|service.?now|infosys|placement|cgpa',
    caseSensitive: false,
  );
  static final _academic = RegExp(
    r'semester|\b[1-4]-[12]\b|notes|assignment|question.?paper|lab.?manual|practical|study.?material|jntu|previous.?paper|mid.?exam|external.?exam|reference.?book|lecture.?notes|subject.?material',
    caseSensitive: false,
  );
  static final _developer = RegExp(
      r'(^|[\\/])((android[\\/]sdk)|\.android|venv|\.venv|conda|anaconda)([\\/]|$)');
  static final _documents =
      RegExp(r'\.(pdf|docx?|odt|rtf|pptx?|xlsx?|csv|zip|rar|7z)$');
  static final _sensitive = RegExp(
      r'(^|[\\/])(downloads?|documents|desktop|pictures|videos|music|onedrive[^\\/]*|projects?|src|source|saved games|saves|config|settings|sessions?|cookies|login data|passwords?|programdata|system32|syswow64|winsxs|system volume information|\$recycle\.bin|quarantine|\.ssh|\.vscode|\.idea)([\\/]|$)'
      r'|[.](pdf|docx?|txt|md|json|ini|yaml|xml|pem|key|pfx|db|sqlite|dart|py|java|js|ts|cs|cpp|c|h|ps1|bat|exe|dll|sys|jpg|png)([.]|$)'
      r'|(^|[\\/])windows[\\/](?!temp[\\/])');
  static final _appData = RegExp(
      r'(^|[\\/])(user data|profiles?|program files( \(x86\))?|appdata[\\/](roaming|local[\\/](?!temp[\\/]))|\.gradle|steamapps|mozilla|bravesoftware|epicgameslauncher|ubisoft game launcher)');
  static final _tempEntry = RegExp(r'(^|[\\/])(temp|tmp)[\\/][^\\/]+$');
  static final _cacheEntry =
      RegExp(r'(^|[\\/])(\.cache[\\/]|caches?[\\/][^\\/]+$)');
  static final _temporarySuffix = RegExp(r'\.(tmp|temp|dmp)$');

  static Safety classify(String path, DateTime modified,
      {bool dedicatedCache = false}) {
    final lower = dedicatedCache
        ? path.toLowerCase().replaceFirst(RegExp(r'\.exe(?=\.\d+\.dmp$)'), '')
        : path.toLowerCase();
    if (_protected.hasMatch(lower) ||
        lower.contains('node_modules') ||
        lower.contains('.git') ||
        _developer.hasMatch(lower)) return Safety.red;
    if (_academic.hasMatch(lower) ||
        _documents.hasMatch(lower) ||
        _sensitive.hasMatch(lower)) return Safety.yellow;
    // A dedicated scan must still match a specific allowlisted cache layout.
    if (dedicatedCache) return Safety.unknown;
    if (_appData.hasMatch(lower)) return Safety.yellow;
    if (!_temporarySuffix.hasMatch(lower)) return Safety.unknown;
    if (_tempEntry.hasMatch(lower))
      return DateTime.now().difference(modified).inDays >= 7
          ? Safety.green
          : Safety.yellow;
    return _cacheEntry.hasMatch(lower) ? Safety.green : Safety.unknown;
  }

  static String reason(String path, Safety safety) => switch (safety) {
        Safety.red =>
          'Potentially protected material based on path keywords; never eligible for cleanup.',
        Safety.yellow =>
          'Protected location, recent or potentially valuable file; review manually. Age and type do not prove disposability.',
        Safety.green =>
          'Temporary-suffix file in a cache/temp directory; verify before explicit cleanup.',
        Safety.unknown => 'Purpose is unclear; excluded from cleanup.',
      };

  static String category(String path) {
    final s = path.toLowerCase();
    if (_protected.hasMatch(s)) return 'Potentially protected';
    if (_academic.hasMatch(s)) return 'Academic';
    if (RegExp(r'[\\/]windows[\\/]temp[\\/]').hasMatch(s))
      return 'Windows temporary';
    if (RegExp(r'[\\/](tmp|temp)[\\/][^\\/]+$').hasMatch(s)) return 'Temporary';
    if (s.contains('.gradle') ||
        s.contains('node_modules') ||
        s.contains('__pycache__') ||
        s.contains('/build/')) return 'Development';
    if (s.contains('download')) return 'Downloads';
    if (s.contains('cache')) return 'Cache';
    if (RegExp(r'\.(jpg|jpeg|png|mp4|mov|mp3)$').hasMatch(s)) return 'Media';
    if (RegExp(r'\.(pdf|docx?|txt|pptx?|xlsx?)$').hasMatch(s))
      return 'Documents';
    return 'Other';
  }
}

class Scanner {
  static Future<ScanResult> scan(
    String root, {
    bool Function()? cancelled,
    void Function(int)? onProgress,
  }) async {
    final result = ScanResult();
    final normalizedRoot = p.normalize(p.absolute(root));
    await checkComponents(normalizedRoot);
    if (await FileSystemEntity.type(normalizedRoot, followLinks: false) !=
        FileSystemEntityType.directory)
      throw FileSystemException('Directory not accessible', normalizedRoot);
    final pending = [Directory(normalizedRoot)];
    while (pending.isNotEmpty && !result.cancelled) {
      if (cancelled?.call() ?? false) {
        result.cancelled = true;
        break;
      }
      final dir = pending.removeLast();
      try {
        if (isReparse(dir.path) || await FileSystemEntity.isLink(dir.path))
          continue;
        await for (final entity
            in dir.list(followLinks: false).handleError((Object e) {
          result.issues.add(ScanIssue(dir.path, e.toString()));
        })) {
          if (cancelled?.call() ?? false) {
            result.cancelled = true;
            break;
          }
          try {
            if (entity is Link || isReparse(entity.path)) continue;
            if (entity is Directory) {
              pending.add(entity);
              continue;
            }
            if (entity is! File) continue;
            final stat = await entity.stat();
            if (stat.type != FileSystemEntityType.file || stat.size < 0)
              throw FileSystemException('Unavailable', entity.path);
            final safety = SafetyEngine.classify(entity.path, stat.modified);
            result.files.add(FoundFile(
                entity,
                stat.size,
                safety,
                SafetyEngine.category(entity.path),
                SafetyEngine.reason(entity.path, safety),
                stat.modified));
            if (result.files.length % 100 == 0)
              onProgress?.call(result.files.length);
            if (cancelled?.call() ?? false) {
              result.cancelled = true;
              break;
            }
          } on FileSystemException catch (e) {
            result.issues.add(ScanIssue(entity.path, e.message));
          }
        }
      } on FileSystemException catch (e) {
        result.issues.add(ScanIssue(dir.path, e.message));
      }
    }
    result.files.sort((a, b) => b.size.compareTo(a.size));
    return result;
  }
}

/// Streaming SHA-256: memory use is bounded by the stream implementation.
Future<String> digest(File file, {bool Function()? cancelled}) async =>
    (await sha256
            .bind(file.openRead().map((chunk) {
              if (cancelled?.call() ?? false) throw const ScanCancelled();
              return chunk;
            }))
            .first)
        .toString();

Future<List<List<FoundFile>>> findDuplicates(
  Iterable<FoundFile> files, {
  bool Function()? cancelled,
  void Function(int checked, int skipped)? onProgress,
}) async {
  var checked = 0, skipped = 0;
  final seen = <String>{};
  final sizeGroups = <int, List<FoundFile>>{};
  for (final f in files) {
    if (seen.length % 2000 == 0) {
      await Future<void>.delayed(Duration.zero);
      if (cancelled?.call() ?? false) throw const ScanCancelled();
    }
    if (!seen.add(p.canonicalize(f.path))) continue;
    sizeGroups.putIfAbsent(f.size, () => []).add(f);
  }
  final duplicates = <List<FoundFile>>[];
  for (final group in sizeGroups.values.where((g) => g.length > 1)) {
    final hashes = <String, List<FoundFile>>{};
    for (final f in group) {
      if (cancelled?.call() ?? false) throw const ScanCancelled();
      try {
        await checkComponents(f.path);
        bool matches(FileStat s) =>
            s.type == FileSystemEntityType.file &&
            s.size == f.size &&
            s.modified == f.modified;
        if (!matches(await f.file.stat())) {
          skipped++;
          continue;
        }
        final hash = await digest(f.file, cancelled: cancelled);
        if (matches(await f.file.stat()))
          hashes.putIfAbsent(hash, () => []).add(f);
        else
          skipped++;
      } on FileSystemException {
        skipped++;
      } finally {
        checked++;
        if (checked % 100 == 0) onProgress?.call(checked, skipped);
      }
    }
    duplicates.addAll(hashes.values.where((g) => g.length > 1));
  }
  onProgress?.call(checked, skipped);
  return duplicates;
}

String formatBytes(int bytes) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  double n = bytes.toDouble();
  int i = 0;
  while (n >= 1024 && i < units.length - 1) {
    n /= 1024;
    i++;
  }
  return '${n.toStringAsFixed(i == 0 ? 0 : 1)} ${units[i]}';
}

/// Freeze only explicitly checked, still eligible rows for the confirmation.
class CleanupPreview {
  CleanupPreview(Iterable<FoundFile> files, Set<String> selection,
      bool Function(String) protected)
      : items = List.unmodifiable({
          for (final f in files)
            if (f.safety == Safety.green &&
                selection.contains(f.path) &&
                !protected(f.path))
              p.canonicalize(f.path): f
        }.values);
  final List<FoundFile> items;
  int get bytes => items.fold<int>(0, (n, f) => n + f.size);
}
