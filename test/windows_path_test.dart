import 'package:flutter_test/flutter_test.dart';
import 'package:cleansweep/safe_operations.dart';

void main() {
  test(
    'Windows lexical containment is case-insensitive and boundary-aware',
    () {
      expect(
        SafeOperations.windowsPathWithin(
          r'C:\Users\Student\Cache',
          r'c:\users\student\cache\file.tmp',
        ),
        isTrue,
      );
      expect(
        SafeOperations.windowsPathWithin(
          r'C:\Data',
          r'C:\Database\private.tmp',
        ),
        isFalse,
      );
      expect(
        SafeOperations.windowsPathWithin(r'C:\Data', r'D:\Data\file.tmp'),
        isFalse,
      );
      expect(
        SafeOperations.windowsPathWithin(
          r'\\server\share\Folder',
          r'\\SERVER\SHARE\folder\child.tmp',
        ),
        isTrue,
      );
      expect(
        SafeOperations.windowsPathWithin(
          r'\\server\share\Folder',
          r'\\server\other\Folder\child.tmp',
        ),
        isFalse,
      );
      expect(SafeOperations.windowsPathWithin(r'C:\Data', r'C:\Data'), isTrue);
      expect(
        SafeOperations.windowsPathWithin(
          r'C:\Data',
          r'C:\Data',
          allowSame: false,
        ),
        isFalse,
      );
    },
  );
}
