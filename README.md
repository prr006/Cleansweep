# CleanSweep

Local-first, safety-oriented storage analyzer built with Flutter. The current implementation provides a responsive Material 3 interface, user-selected recursive folder scans, file-size/category summaries, academic and protected-document heuristics, large-file filtering, same-size duplicate candidates, cancellation, and local SQLite scan summaries where the platform's SQLite driver is available.

## Safety and scope

CleanSweep does not automatically delete, quarantine, or modify files. Cleanup and quarantine controls are intentionally disabled: this release is an analyzer, not a claim of a completed secure cleanup workflow. GREEN means a heuristic temporary-file candidate and still requires human review. RED classifications take precedence for recognized sensitive names; heuristics cannot guarantee identification, so review files and choose folders carefully. Same-size files are not confirmed duplicates. Scanning follows no symbolic links, tolerates inaccessible entries, and is limited to the folder chosen through the platform picker and its granted permissions.

No files or scan data are uploaded. The optional local scan-history database is stored in the application's support directory. Android/iOS access is limited by system picker grants and sandbox policies; this app does not access other apps' private data or claim unrestricted device storage access. The database initialization can be extended with platform-specific drivers for mobile as deployment needs require.

## Requirements and run

Install Flutter 3.24+ (Dart 3.5+), then:

```sh
flutter pub get
flutter run -d <device>
flutter test
```

Desktop builds:

```sh
flutter build windows
flutter build linux
flutter build macos
```

Mobile builds:

```sh
flutter build apk
flutter build appbundle
flutter build ios
```

iOS builds require macOS and Xcode. Desktop toolchains (Visual Studio on Windows, GTK development packages on Linux, Xcode on macOS) must be installed. Android builds need Android Studio/SDK and a configured device or emulator.

## Current feature boundaries

The app is a functional scanning foundation, not the full platform-integrated suite. It does not yet query OS-wide capacity, access native MediaStore/Files APIs beyond the chosen folder picker, implement OCR, browser/game-specific cache APIs, real duplicate hashing in the UI, encrypted metadata, platform recycle-bin integration, or safe quarantine/restore. These are not simulated. Use only test data for development; this app performs no cleanup operation.
