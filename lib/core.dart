import 'dart:io';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

enum Safety { green, yellow, red, unknown }
class FoundFile {
  FoundFile(this.file, this.size, this.safety, this.category, this.reason, this.modified);
  final File file; final int size; final Safety safety; final String category, reason; final DateTime modified;
  String get path => file.path;
  String get name => p.basename(path);
}
class ScanResult {
  final List<FoundFile> files = [];
  int errors = 0;
  int get total => files.fold(0, (a, f) => a + f.size);
}

class SafetyEngine {
  static final _red = RegExp(r'aadhaar|aadhar|pan.?card|passport|voter.?id|driving.?licen[cs]e|certificate|marksheet|memo|transcript|resume|\bcv\b|offer.?letter|experience.?letter|medical|legal|financial|degree|ssc|intermediate|internship.?completion|service.?now|infosys', caseSensitive:false);
  static final _academic = RegExp(r'semester|\b[1-4]-[12]\b|notes|assignment|question.?paper|lab.?manual|practical|study.?material|jntu|previous.?paper|mid.?exam|external.?exam|reference.?book|lecture.?notes|subject.?material', caseSensitive:false);
  static final _temporary = RegExp(r'(^|[\\/])(\.cache|cache|tmp|temp|\.gradle/caches|__pycache__)([\\/]|$)', caseSensitive:false);
  static Safety classify(String path, DateTime modified) {
    final lower = path.toLowerCase();
    if (_red.hasMatch(lower)) return Safety.red;
    if (_temporary.hasMatch(lower) && RegExp(r'\.(tmp|temp|log|dmp)$').hasMatch(lower)) return Safety.green;
    if (_academic.hasMatch(lower) || RegExp(r'\.(pdf|docx?|odt|rtf|pptx?|xlsx?|csv|zip|rar|7z)$').hasMatch(lower)) return Safety.yellow;
    if (lower.contains('node_modules') || lower.contains('.git') || lower.contains('android/sdk') || lower.contains('\.android')) return Safety.red;
    return Safety.unknown;
  }
  static String reason(String path, Safety safety) => switch(safety) { Safety.red => 'Protected or potentially important; excluded from cleanup.', Safety.yellow => 'Review this item; age or type does not prove it is disposable.', Safety.green => 'Recognized temporary/cache candidate; inspect before removal.', Safety.unknown => 'Purpose is unclear; leave untouched unless you recognize it.' };
  static String category(String path) {
    final s = path.toLowerCase();
    if (_red.hasMatch(s)) return 'Protected documents';
    if (_academic.hasMatch(s)) return 'Academic';
    if (s.contains('.gradle') || s.contains('node_modules') || s.contains('__pycache__') || s.contains('/build/')) return 'Development';
    if (s.contains('download')) return 'Downloads'; if (s.contains('cache')) return 'Cache';
    if (RegExp(r'\.(jpg|jpeg|png|mp4|mov|mp3)$').hasMatch(s)) return 'Media';
    if (RegExp(r'\.(pdf|docx?|txt|pptx?|xlsx?)$').hasMatch(s)) return 'Documents'; return 'Other';
  }
}

class Scanner {
  static Future<ScanResult> scan(String root, {bool Function()? cancelled, void Function(int)? onProgress}) async {
    final result = ScanResult(); final dir = Directory(root); var seen = 0;
    if (!await dir.exists()) throw FileSystemException('Folder is unavailable', root);
    await for (final entity in dir.list(recursive:true, followLinks:false)) {
      if (cancelled?.call() ?? false) break;
      if (entity is! File) continue;
      try {
        final stat = await entity.stat(); if (stat.type != FileSystemEntityType.file) continue;
        final safety = SafetyEngine.classify(entity.path, stat.modified);
        result.files.add(FoundFile(entity, stat.size, safety, SafetyEngine.category(entity.path), SafetyEngine.reason(entity.path, safety), stat.modified));
      } on FileSystemException { result.errors++; }
      seen++; if (seen % 100 == 0) onProgress?.call(seen);
    }
    result.files.sort((a,b) => b.size.compareTo(a.size)); return result;
  }
}

Future<String> digest(File file) async => sha256.convert(await file.openRead().fold<List<int>>(<int>[], (a,b)=>a..addAll(b))).toString();
String formatBytes(int bytes) { const units=['B','KB','MB','GB','TB']; double n=bytes.toDouble(); int i=0; while(n>=1024 && i<units.length-1){n/=1024;i++;} return '${n.toStringAsFixed(i==0?0:1)} ${units[i]}'; }
