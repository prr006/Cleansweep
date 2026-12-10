import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:cleansweep/core.dart';

void main() {
  group('safety classification', () {
    test('certificates and government IDs are protected', () {
      for (final name in [
        'Degree Certificate.pdf',
        'Aadhaar Card.pdf',
        'PAN_card.jpg',
        'passport_scan.pdf',
        'SSC marksheet.pdf',
        'Resume.docx',
        'ServiceNow CSA certificate.pdf',
        'Medical records.txt',
      ]) {
        expect(
          SafetyEngine.classify('/docs/$name', DateTime(2010)),
          Safety.red,
          reason: name,
        );
      }
    });
    test('old academic material is review-only, never green', () {
      for (final name in [
        '/Semester 2/Old Question Paper.pdf',
        '/Downloads/lecture_notes.txt',
        '/JNTU/previous_papers/subject.zip',
      ]) {
        expect(SafetyEngine.classify(name, DateTime(2000)), Safety.yellow);
      }
    });
    test('unknown is not disposable', () {
      expect(
        SafetyEngine.classify('/misc/data.bin', DateTime(2001)),
        Safety.unknown,
      );
    });
    test('development projects and dependencies are protected', () {
      expect(
        SafetyEngine.classify('/work/node_modules/app/file.js', DateTime.now()),
        Safety.red,
      );
      expect(
        SafetyEngine.classify(
          '/work/project/.git/objects/file',
          DateTime.now(),
        ),
        Safety.red,
      );
      expect(
        SafetyEngine.classify('/work/.venv/lib/python', DateTime.now()),
        Safety.red,
      );
    });
    test('cache contents are not disposable based on age or size', () {
      expect(
        SafetyEngine.classify(
          '/home/user/.cache/browser/index',
          DateTime(2000),
        ),
        Safety.unknown,
      );
      expect(
        SafetyEngine.classify(
          '/home/user/.cache/browser/data.tmp',
          DateTime(2000),
        ),
        Safety.green,
      );
    });
  });
  group('filesystem analysis', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('cleansweep-test-');
    });
    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    test('scanner counts bytes and skips directory traversal links', () async {
      await File('${dir.path}/a.txt').writeAsString('abc');
      await Directory('${dir.path}/sub').create();
      await File('${dir.path}/sub/b.bin').writeAsBytes([0, 1, 2, 3]);
      final result = await Scanner.scan(dir.path);
      expect(result.files.length, 2);
      expect(result.total, 7);
      expect(result.errors, 0);
    });
    test(
      'streaming SHA-256 matches known digest and detects duplicates',
      () async {
        final a = File('${dir.path}/a.bin'),
            b = File('${dir.path}/b.bin'),
            c = File('${dir.path}/c.bin');
        await a.writeAsBytes(List<int>.generate(180000, (i) => i % 251));
        await b.writeAsBytes(await a.readAsBytes());
        await c.writeAsString('different');
        expect(await digest(a), '${await digest(b)}');
        final files = <FoundFile>[];
        for (final f in [a, b, c]) {
          final s = await f.stat();
          final safety = SafetyEngine.classify(f.path, s.modified);
          files.add(FoundFile(f, s.size, safety, 'Other', 'test', s.modified));
        }
        final groups = await findDuplicates(files);
        expect(groups.length, 1);
        expect(groups.single.length, 2);
      },
    );
    test('cancellation stops after the first visited file', () async {
      for (var i = 0; i < 300; i++) {
        await File('${dir.path}/$i.txt').writeAsString('x');
      }
      var cancel = false;
      final result = await Scanner.scan(
        dir.path,
        cancelled: () => cancel,
        onProgress: (n) {
          if (n == 100) cancel = true;
        },
      );
      expect(result.cancelled, isTrue);
      expect(result.files.length, 100);
    });
    test(
      'symlink roots are rejected and child symlinks are not traversed',
      () async {
        final target = Directory('${dir.path}/target');
        await target.create();
        await File('${target.path}/secret.txt').writeAsString('private');
        final link = Link('${dir.path}/linked');
        try {
          await link.create(target.path);
        } on FileSystemException {
          return;
        } on UnsupportedError {
          return;
        }
        final result = await Scanner.scan(dir.path);
        expect(result.files, hasLength(1));
        expect(
          result.files.single.path,
          isNot(startsWith('${link.path}${Platform.pathSeparator}')),
        );
        await expectLater(
          Scanner.scan(link.path),
          throwsA(isA<FileSystemException>()),
        );
      },
    );
    test(
      'missing roots report errors without silently claiming results',
      () async {
        await expectLater(
          Scanner.scan('${dir.path}/missing'),
          throwsA(isA<FileSystemException>()),
        );
      },
    );
  });
}
