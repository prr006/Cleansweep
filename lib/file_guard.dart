import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

String windowsTool(String relative) => p.windows
    .join(Platform.environment['SystemRoot'] ?? r'C:\Windows', relative);

bool localWindowsPath(String path) {
  final value = path.replaceAll('/', r'\');
  if (!RegExp(r'^[a-zA-Z]:\\').hasMatch(value)) return false;
  return value.substring(3).split(r'\').every((part) => !RegExp(
          r'[:*?"<>|]|[. ]$|~\d+(\.|$)|^(con|prn|aux|nul|com\d|lpt\d)(\.|$)',
          caseSensitive: false)
      .hasMatch(part));
}

final _kernel = DynamicLibrary.open('kernel32.dll');
final _attributes = _kernel.lookupFunction<Uint32 Function(Pointer<Utf16>),
    int Function(Pointer<Utf16>)>('GetFileAttributesW');

bool isReparse(String path) {
  if (!Platform.isWindows) return false;
  final ptr = path.toNativeUtf16();
  try {
    final flags = _attributes(ptr);
    if (flags == 0xffffffff)
      throw FileSystemException('Attributes unavailable', path);
    return flags & 0x400 != 0;
  } finally {
    malloc.free(ptr);
  }
}

Future<void> checkComponents(String path) async {
  if (!p.isAbsolute(path) ||
      p.split(path).contains('..') ||
      (Platform.isWindows && !localWindowsPath(path)))
    throw FileSystemException('Unsafe or non-local path', path);
  var cursor = p.normalize(path);
  while (true) {
    final type = await FileSystemEntity.type(cursor, followLinks: false);
    if (type == FileSystemEntityType.link ||
        (type != FileSystemEntityType.notFound && isReparse(cursor)))
      throw FileSystemException(
          'Links and reparse points are excluded', cursor);
    final next = p.dirname(cursor);
    if (next == cursor) return;
    cursor = next;
  }
}

// CopyFileW with bFailIfExists avoids opening an exclusively created file a
// second time, and preserves NTFS streams. Run the blocking copy off the UI.
Future<void> copyWindows(String source, String target) => Isolate.run(() {
      final copy = _kernel.lookupFunction<
          Int32 Function(Pointer<Utf16>, Pointer<Utf16>, Int32),
          int Function(Pointer<Utf16>, Pointer<Utf16>, int)>('CopyFileW');
      final from = source.toNativeUtf16(), to = target.toNativeUtf16();
      try {
        if (copy(from, to, 1) == 0)
          throw FileSystemException(
              'Exclusive copy failed (conflict, permissions, lock or space)',
              target);
      } finally {
        malloc.free(from);
        malloc.free(to);
      }
    });

// On Windows bind the final hash, lock and disposition to the SAME file.
// No write/delete sharing, no following a replacement reparse point.
Future<void> removeVerified(
    File file, String expected, Future<void> Function() validate) async {
  await checkComponents(file.path);
  if (!Platform.isWindows) {
    if ((await sha256.bind(file.openRead()).first).toString() != expected)
      throw StateError('File changed; retained');
    await validate();
    await file.delete();
    return;
  }
  final open = _kernel.lookupFunction<
      IntPtr Function(Pointer<Utf16>, Uint32, Uint32, Pointer<Void>, Uint32,
          Uint32, IntPtr),
      int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int,
          int)>('CreateFileW');
  final close = _kernel
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
  final read = _kernel.lookupFunction<
      Int32 Function(
          IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<Void>),
      int Function(int, Pointer<Uint8>, int, Pointer<Uint32>,
          Pointer<Void>)>('ReadFile');
  final info = _kernel.lookupFunction<Int32 Function(IntPtr, Pointer<Uint32>),
      int Function(int, Pointer<Uint32>)>('GetFileInformationByHandle');
  final streamInfo = _kernel.lookupFunction<
      Int32 Function(IntPtr, Int32, Pointer<Uint8>, Uint32),
      int Function(
          int, int, Pointer<Uint8>, int)>('GetFileInformationByHandleEx');
  final disposition = _kernel.lookupFunction<
      Int32 Function(IntPtr, Int32, Pointer<Uint8>, Uint32),
      int Function(
          int, int, Pointer<Uint8>, int)>('SetFileInformationByHandle');
  final name = file.path.toNativeUtf16();
  // GENERIC_READ | DELETE, exclusive, OPEN_EXISTING, OPEN_REPARSE_POINT
  final handle = open(name, 0x80010000, 0, nullptr, 3, 0x200000, 0);
  malloc.free(name);
  if (handle == -1)
    throw FileSystemException('File in use or access denied', file.path);
  const chunk = 256 * 1024;
  final data = calloc<Uint8>(chunk), words = calloc<Uint32>(13);
  try {
    // BY_HANDLE_FILE_INFORMATION: attributes and nNumberOfLinks
    if (info(handle, words) == 0 || words[0] & 0x414 != 0 || words[10] != 1)
      throw StateError('Cannot verify a single regular, non-system file');
    // FileStreamInfo: reject multiple streams (including Zone.Identifier)
    // and unsupported filesystems. SHA-256 covers the unnamed stream only.
    if (streamInfo(handle, 7, data, chunk) == 0 ||
        data.cast<Uint32>().value != 0)
      throw StateError('Cannot verify single-stream file; retained');
    Stream<List<int>> contents() async* {
      while (true) {
        if (read(handle, data, chunk, words, nullptr) == 0)
          throw FileSystemException('Read failed', file.path);
        if (words.value == 0) return;
        yield data.asTypedList(words.value);
        await Future<void>.delayed(Duration.zero);
      }
    }

    if ((await sha256.bind(contents()).first).toString() != expected)
      throw StateError('File changed; retained');
    await validate();
    data.cast<Uint32>().value = 1;
    if (disposition(handle, 4, data, 4) == 0)
      throw FileSystemException('Windows refused file disposition', file.path);
  } finally {
    close(handle);
    calloc.free(data);
    calloc.free(words);
  }
}

/// TEMP often contains a DOS short name. Resolve an existing environment
/// directory before discovery so path-based protections see the long spelling.
/// Never use this to rewrite a requested deletion target.
String expandedDirectory(String path) {
  if (!Platform.isWindows || !path.contains('~')) return path;
  final expand = _kernel.lookupFunction<
      Uint32 Function(Pointer<Utf16>, Pointer<Utf16>, Uint32),
      int Function(Pointer<Utf16>, Pointer<Utf16>, int)>('GetLongPathNameW');
  final input = path.toNativeUtf16();
  const capacity = 32768;
  final output = calloc<Uint16>(capacity);
  try {
    final length = expand(input, output.cast<Utf16>(), capacity);
    if (length == 0 || length >= capacity)
      throw FileSystemException('Cannot resolve directory alias', path);
    return output.cast<Utf16>().toDartString(length: length);
  } finally {
    malloc.free(input);
    calloc.free(output);
  }
}
