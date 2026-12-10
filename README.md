# CleanSweep

CleanSweep is a local-first Flutter storage analyzer. This branch preserves the existing dark Material 3 UI and provides user-selected folder scanning, conservative classification, streaming SHA-256 duplicate verification, local SQLite scan history, manual protected path rules, and explicit quarantine/restore for individually selected GREEN files.

## Safety behavior

- Scans only a user-selected directory. No claim of unrestricted or whole-device access.
- Recursive scanning does not follow symbolic links, checks cancellation, and records inaccessible-entry issues. Windows junction/reparse-point behavior is subject to Dart/platform filesystem APIs and has not been tested here.
- GREEN is a **heuristic candidate**, not proof that contents are disposable: currently a `.tmp`, `.temp`, or `.dmp` file under a recognized cache/temp subtree. It is never automatically selected. The user sees each path, size, category, reason and a confirmation preview before quarantine.
- YELLOW document/academic-like files are review-only; RED path-keyword and known development-data rules are excluded; UNKNOWN is excluded. These filename/path heuristics can miss sensitive material and cannot replace human review.
- Manual file and directory rules are stored locally in SQLite and excluded from Smart Cleanup. Removing a manual rule does not override an automatic RED classification.
- Quarantine accepts only GREEN regular files, never directories. It revalidates path, file type, size and modification time, hashes the source and copied file, and refuses restore conflicts/overwrites. Quarantine is reversible only while its stored copy remains intact.
- No permanent deletion is exposed in the UI. A low-level service method for permanent removal is not connected to user controls.
- Interrupted records are displayed for review but automatic crash reconciliation is not implemented. OS Trash/Recycle Bin integration is not implemented.
- Browser, game launcher, storage capacity/volume reporting, native MediaStore/Files provider integration, OCR, full category/age/extension analysis and broader platform cache operations are not implemented. Browser/gaming screens state this limitation.
- Desktop uses SQLite FFI; mobile uses the `sqflite` platform driver. File picker access is limited to OS-granted/user-selected locations. Mobile picker behavior may not return ordinary filesystem paths for every provider.

## Development

Requires Flutter 3.27+ and its compatible bundled Dart SDK, plus platform build toolchains.

```sh
flutter pub get
flutter analyze
flutter test
flutter run -d <device>
```

Build targets when toolchains are installed:

```sh
flutter build windows
flutter build linux
flutter build macos
flutter build apk
flutter build appbundle
flutter build ios
```

iOS builds require macOS and Xcode. Windows desktop builds require Visual Studio C++ tools; Linux requires Flutter Linux desktop dependencies; Android requires Android SDK/NDK setup.

## Data and tests

Local SQLite stores scan summaries, manual protected paths, quarantine metadata and operation state; file contents are never stored in SQLite. No telemetry, account, external AI, or cloud upload is configured. Automated tests use temporary sandbox directories and synthetic data. The current development environment does not have Flutter installed, so tests/builds must be run in a Flutter-equipped environment before release.
