# CleanSweep

CleanSweep is a local-first Flutter storage analyzer. This repository retains its original dark Material 3 interface and adds bounded-memory streaming SHA-256, a safer user-selected-folder scanner, conservative classifications, duplicate verification, SQLite scan summaries, and a low-level explicitly confirmed file quarantine/restore service.

## Safety behavior

- Scans only a user-selected directory; there is no claim of unrestricted or whole-device access.
- Does not follow links while recursively traversing. An inaccessible entry is recorded as a scan issue rather than silently counted as a clean scan.
- GREEN is a heuristic candidate only: a `.tmp`, `.temp`, or `.dmp` file in a recognized cache/temp subtree. It is not an automatic delete instruction.
- YELLOW is document/academic-like and review-only. RED is a path-keyword or known development-data protection heuristic. UNKNOWN is excluded.
- Filename/path heuristics cannot reliably identify sensitive files. Use the `SafeOperations.protectPath` API for manually persisted path protections; the current interface does not yet expose manual protection management.
- Duplicate detection groups equal sizes and verifies content with streaming SHA-256. It does not delete anything.
- File removal is not wired into the UI. The low-level `SafeOperations` API supports explicitly confirmed individual-file quarantine and integrity-checked, conflict-safe restore, but is not exposed as a user cleanup workflow. Automatic crash/interruption reconciliation and OS Trash/Recycle Bin integration are not implemented; interrupted records need manual recovery and must not be treated as completed. Do not call the API without presenting a full preview and obtaining explicit consent.
- No browser, game launcher, OS trash, drive-volume, MediaStore, OCR, or platform-wide cache operations are implemented. Browser and gaming views explicitly state this limitation. Android/iOS access remains bounded by the user folder picker and OS permission grants.

## Development

Requires Flutter 3.27+ and its bundled compatible Dart SDK (the UI uses recent Material APIs), plus platform build toolchains.

```sh
flutter pub get
flutter analyze
flutter test
flutter run -d <device>
```

Build targets when their toolchains are installed:

```sh
flutter build windows
flutter build linux
flutter build macos
flutter build apk
flutter build appbundle
flutter build ios
```

iOS builds require macOS and Xcode. Windows desktop builds require Visual Studio C++ tools; Linux requires Flutter's Linux desktop dependencies; Android requires Android SDK/NDK setup. Desktop SQLite uses `sqflite_common_ffi`; mobile SQLite uses `sqflite`.

## Local data

SQLite scan summaries, protected-path rules, quarantine state, and operation records are stored in the application's support directory. No file contents are stored and no network or telemetry service is configured. The app is offline-capable.
