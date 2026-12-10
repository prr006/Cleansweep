import 'dart:io';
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
  static final _knownCachePath = RegExp(
    r'(^|[\\/])((\.gradle[\\/]caches)|(\.cache)|(cache)|(caches)|(tmp)|(temp)|(\_\_pycache\_\_))[\\/]',
    caseSensitive: false,
  );
  static final _temporarySuffix = RegExp(
    r'\.(tmp|temp|dmp)$',
    caseSensitive: false,
  );

  static Safety classify(String path, DateTime modified) {
    final lower = path.toLowerCase();
    if (_protected.hasMatch(lower)) return Safety.red;
    if (lower.contains('node_modules') ||
        lower.contains('.git') ||
        RegExp(
          r'(^|[\\/])((android[\\/]sdk)|\.android|venv|\.venv|conda|anaconda)([\\/]|$)',
          caseSensitive: false,
        ).hasMatch(lower)) {
      return Safety.red;
    }
    if (_academic.hasMatch(lower) ||
        RegExp(
          r'\.(pdf|docx?|odt|rtf|pptx?|xlsx?|csv|zip|rar|7z)$',
          caseSensitive: false,
        ).hasMatch(lower)) return Safety.yellow;
    // GREEN is restricted to unmistakable temporary files inside a recognized
    // temporary/cache subtree. It is only a candidate, not deletion approval.
    if (_knownCachePath.hasMatch(path) && _temporarySuffix.hasMatch(lower))
      return Safety.green;
    return Safety.unknown;
  }

  static String reason(String path, Safety safety) => switch (safety) {
        Safety.red =>
          'Potentially protected material based on path keywords; never eligible for cleanup.',
        Safety.yellow =>
          'Academic or document-like material; review manually. Age and type do not prove disposability.',
        Safety.green =>
          'Temporary-suffix file in a recognized cache/temp subtree; verify before explicit cleanup.',
        Safety.unknown => 'Purpose is unclear; excluded from cleanup.',
      };

  static String category(String path) {
    final s = path.toLowerCase();
    if (_protected.hasMatch(s)) return 'Potentially protected';
    if (_academic.hasMatch(s)) return 'Academic';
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
    final dir = Directory(normalizedRoot);
    try {
      final rootType = await FileSystemEntity.type(
        normalizedRoot,
        followLinks: false,
      );
      if (rootType != FileSystemEntityType.directory)
        throw FileSystemException(
          'Selected path is not an accessible directory',
          normalizedRoot,
        );
      var seen = 0;
      // followLinks:false prevents traversal through symbolic links. Do not use
      // stat on links unless needed; each error is recorded, not fatal.
      await for (final entity in dir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (cancelled?.call() ?? false) {
          result.cancelled = true;
          break;
        }
        if (entity is! File) continue;
        try {
          final type = await FileSystemEntity.type(
            entity.path,
            followLinks: false,
          );
          if (type != FileSystemEntityType.file) continue;
          final stat = await entity.stat();
          final safety = SafetyEngine.classify(entity.path, stat.modified);
          result.files.add(
            FoundFile(
              entity,
              stat.size,
              safety,
              SafetyEngine.category(entity.path),
              SafetyEngine.reason(entity.path, safety),
              stat.modified,
            ),
          );
        } on FileSystemException catch (e) {
          result.issues.add(ScanIssue(entity.path, e.message));
        } on OSError catch (e) {
          result.issues.add(ScanIssue(entity.path, e.message));
        }
        seen++;
        if (seen % 100 == 0) onProgress?.call(seen);
        if (cancelled?.call() ?? false) {
          result.cancelled = true;
          break;
        }
      }
    } on FileSystemException catch (e) {
      result.issues.add(ScanIssue(e.path ?? normalizedRoot, e.message));
      if (result.files.isEmpty) rethrow;
    }
    result.files.sort((a, b) => b.size.compareTo(a.size));
    return result;
  }
}

/// Streaming SHA-256: memory use is bounded by the stream implementation.
Future<String> digest(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();

Future<List<List<FoundFile>>> findDuplicates(
  Iterable<FoundFile> files, {
  bool Function()? cancelled,
}) async {
  final sizeGroups = <int, List<FoundFile>>{};
  for (final f in files) {
    sizeGroups.putIfAbsent(f.size, () => []).add(f);
  }
  final duplicates = <List<FoundFile>>[];
  for (final group in sizeGroups.values.where((g) => g.length > 1)) {
    final hashes = <String, List<FoundFile>>{};
    for (final f in group) {
      if (cancelled?.call() ?? false) throw const ScanCancelled();
      try {
        hashes.putIfAbsent(await digest(f.file), () => []).add(f);
      } on FileSystemException {
        /* inaccessible files cannot be verified */
      }
    }
    duplicates.addAll(hashes.values.where((g) => g.length > 1));
  }
  return duplicates;
}

String formatBytes(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  double n = bytes.toDouble();
  int i = 0;
  while (n >= 1024 && i < units.length - 1) {
    n /= 1024;
    i++;
  }
  return '${n.toStringAsFixed(i == 0 ? 0 : 1)} ${units[i]}';
}
