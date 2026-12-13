# CleanSweep

CleanSweep is a Windows-first Flutter storage analyzer and **manual**, reversible-first cleanup utility. It does not schedule cleanups, empty folders, terminate processes, change the registry, request elevation or upload scan results. Files are not expendable just because they are old, large or duplicated.

## Install and run on Windows

Use Windows 10/11 x64 as a standard user. For an existing CI build, open a successful **Flutter CI → Windows desktop build** run for a revision you trust. Download `CleanSweep-Windows-x64`, extract the **whole** archive and launch `cleansweep.exe` alongside its DLLs and `data` directory. This is an unsigned portable build, not an installer. Some PCs need the Microsoft Visual C++ 2015–2022 x64 runtime. Do not bypass organizational security policies.

To build instead, install Git, Flutter **3.35.7** stable (including its bundled Dart SDK), and Visual Studio 2022 with **Desktop development with C++**, CMake and a Windows SDK. Put `flutter\bin` on PATH. Enable Windows Developer Mode if the Flutter tooling needs plugin symlinks. In PowerShell, from a checkout of this revision:

```powershell
flutter --version
flutter doctor -v
flutter config --enable-windows-desktop
flutter pub get
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
if (!(Test-Path .\windows\CMakeLists.txt)) { flutter create --platforms=windows . }
flutter pub get
flutter run -d windows
# Quit the debug session, then:
flutter build windows --release
.\build\windows\x64\runner\Release\cleansweep.exe
```

Runners are generated locally, not stored in this repository. Run checks before scaffolding, or use a disposable checkout to avoid unrelated generated files. Distribute the entire `Release` directory. CI runs the Dart format check, analysis and Flutter tests on Ubuntu, runs the file guard tests on Windows Server 2022, and builds Windows x64 and Android releases. A build or file-guard test is **not** a desktop GUI smoke test.

## Using CleanSweep

1. **Dashboard** shows OS-reported capacity, used/free bytes and usage bars. Choose **Scan drive** on a lettered volume or **Scan a folder**. A scan replaces the current in-memory results, not your files. Cancel keeps partial results. Inspect **issues** for failures, then reconnect media or change scope and rescan.
2. **Storage Analyzer** sorts by size. Filter categories, or search a path, extension or name and press Enter. Click a file to inspect metadata and protect it. **Large Files** defaults to 100 MiB; change this in Settings. **Academic Review** is informational.
3. **Duplicate Finder** groups different paths by size and streaming SHA-256. Open a group to compare locations and protect important copies. Duplicate status does **not** make a file eligible for removal. Repeated bytes are an upper bound, not a guarantee of disk savings.
4. **Protected Documents** adds file or folder rules. Descendants of a protected directory cannot be cleaned. Protect valuable nonstandard locations, especially redirected personal folders, before scanning.
5. For dedicated cleanup use **Windows & Temp**, **Browser Cleanup**, **Development Cleanup** or **Gaming Cleanup**. Close the relevant apps and builds first. Each scan is explicit. **Smart Cleanup** shows eligible and review-only results. Select individual files, review the exact paths, classifications and sizes, then confirm quarantine. Changing category clears selection. Cancellation during cleanup stops **between** files; completed moves stay in quarantine.
6. **Quarantine** verifies saved copies. Restore refuses conflicts and never intentionally overwrites an existing target. A separate, explicitly confirmed **Permanently remove** action destroys one verified quarantine copy, bypassing the Recycle Bin. This is irreversible. Check that you do not need the file first. No automatic retention expiry is configured.
7. **Scan History** records the root, time, count, logical bytes, errors and completion/cancellation. Enable **Remember previous results** in Settings to save a read-only snapshot of up to the 1,000 largest files per subsequent scan. Click a summary to view it. Clearing scans also clears snapshots, not activity, rules, files or quarantine. **Activity Log** displays recent state transitions and UI operation failures.

**Space accounting:** sizes are logical bytes, displayed in binary units. A quarantine move requires temporary free space for the copy. Moving between drives may shift usage; on the same volume it normally frees no space. Confirmed permanent removal releases the managed copy. Compression, sparse files, hard links and concurrent writes can change actual volume deltas. Refresh the dashboard for current capacity.

## Cleanup scope

| Source | Discovery and policy |
| --- | --- |
| Folder or drive | Conservative `.tmp`, `.temp` and `.dmp` candidates in cache directories and direct temp entries. Common project markers are checked before generic quarantine. Downloads, documents, academic material, credentials, browser profiles, system and development paths have explicit exclusions. |
| Windows and user temp | Existing `SystemRoot\Temp`, `TEMP`, `TMP` and Local AppData Temp directories. Dedicated scans check direct, simple temporary names at least seven days old. A custom temp root not named Temp or Tmp is not automatically trusted. Windows can deny access; no elevation fallback. |
| Applications and thumbnails | Local `CrashDumps` process dumps older than seven days. Dumps can contain sensitive memory. Explorer `thumbcache_` databases are **review only**; use the Windows Storage shortcut for OS-managed cleanup. |
| Browsers | Enumerates existing Chrome, Edge and Brave Default/numbered profiles, then only Cache, GPUCache and Code Cache roots. Firefox profile `cache2` entries. Only recognized cache layouts qualify, never a whole profile, cookies, passwords or sessions. |
| Development / Android | Gradle `modules-2` cached JAR/AAR downloads (not SDKs, projects or emulators), pip HTTP/cache entries, Conda package archives, npm content-addressed cache and VS Code cache. Clearing downloads can break offline builds. |
| Gaming | Steam shader-cache entries and recognized Epic web-cache, Ubisoft and EA cache layouts. No games, libraries, saves or launcher profiles are removed as units. |
| Possible leftovers | Dedicated application data folders without a matching installation hint are flagged for manual review. Portable installs can be missed. This is not a general uninstaller. |
| Recycle Bin | Read-only Windows Shell inventory and an Explorer shortcut for native selection, confirmation and restore. Missing sizes are unknown. CleanSweep does not unlink `$I` / `$R` files, perform an indiscriminate empty operation or log actions performed outside the app. |

Discovery uses existing data roots, profile enumeration, user and machine uninstall registry hints, PATH application names and Steam's registered install path. It honors `PIP_CACHE_DIR`, `CONDA_ROOT`, `GRADLE_USER_HOME`, `NPM_CONFIG_CACHE` and `STEAM_PATH`. It does not parse every tool's configuration, other user accounts, policy overrides, relocated browser profiles or additional Steam libraries. Unknown/mismatched cache entries are for review. A missing/running process inventory cannot authorize dedicated app-cache cleanup; close the app and scan again. Process names cannot identify every fork, background service or active game.

## Architecture and safety

- `lib/main.dart`, `results_browser.dart`, `cleanup_panel.dart`: Material 3 desktop shell, lazy result lists and explicit selection/confirmation. No deletion by category, wildcard or directory tree.
- `core.dart`: asynchronous, no-follow directory walk with per-directory error recovery, safety engine, preview model and cancellable streaming SHA-256. Scans retain metadata in RAM. Very large scans, sorting, filtering and hashing can still consume considerable resources.
- `storage_overview.dart`: read-only Windows PowerShell `Get-Volume`, Unix `df`, and the local `packages/storage_volume_info` Android/iOS method channel. Unlettered volumes can provide capacity without a scan action. Volume totals describe reported mounts, not necessarily unique physical disks.
- `cleanup_discovery.dart` and `windows_apps.dart`: allowlisted cache patterns, installation hints, process checks via `tasklist`, and Shell inventory. Windows PowerShell and access to the relevant OS services are needed. No command is composed from a selected filename.
- `file_guard.dart`: Dart FFI to kernel32. Rejects non-local Windows syntax, alternate stream paths, short aliases and reparse points. Expands short environment temp roots before enumeration. `CopyFileW` uses fail-if-exists in an isolate. Final removal opens an exclusive handle, checks attributes, link count and stream information, hashes that handle and requests disposition on that same handle only after validation. Unsupported filesystems, extra streams, hard links, locks and permissions can prevent completion. Prefer local NTFS.
- `safe_operations.dart`: SQLite schema v4 in application support storage. Earlier `scans`, `protected_paths`, `quarantine` and `cleanup_history` records are retained; v4 adds `snapshots`, `preferences`, an index and audit triggers. Summary and snapshot writes are transactional. State transitions and their audit rows commit together. The DB, paths and managed `quarantine` folder are local, **not encrypted by CleanSweep**. Keep them private. Do not move or uninstall the support directory while recovery is pending.

Quarantine verifies scan metadata, scope and eligibility, writes a `moving` record, copies exclusively, checks both SHA-256 digests and source metadata, and rechecks protection immediately before removal. Restore uses `restoring`, verifies the copy and destination, and restores the modified time before removing the managed copy. Quarantine is not a backup. Multi-file operations are independent, not all-or-nothing.

Opening Quarantine reconciles interrupted records without deleting evidence. A verified stored-only copy can become `quarantined`. Duplicate, changed, corrupt, missing, inaccessible and unknown states require manual attention; preserve both locations and consult backups. Only `restored` and `removed` are terminal. Database and filesystem changes cannot be a single atomic transaction. A crash after unlink but before the database commit may leave an ambiguous record. No recovery can recreate missing bytes.

Safety rules are heuristics, not proof of file contents. Review every selection. Avoid hostile or rapidly changing trees; path checks cannot exclude every concurrent ancestor replacement, same-size/time substitution, or process restart. Owner checks apply to dedicated cache scans, not arbitrary user-selected files. On non-Windows targets copy/delete uses Dart path APIs with weaker race protection. Never grant administrative rights to force cleanup of a denied file.

## Dependencies, tests and other platforms

`pubspec.yaml` declares Flutter, file_picker, path/path_provider, crypto, ffi, sqflite and sqflite_common_ffi, intl and the local volume plugin. Tests use flutter_test and disposable synthetic files, SQLite databases, mocked platform responses and a confirmation widget harness. Use `dart format lib test` to apply formatting. For release validation, additionally smoke-test the actual Windows UI with a disposable directory, verify cancel/restore/conflict handling and check volumes under a standard account.

Android support is retained for the existing picker, sandbox-accessible files and `StatFs` capacity. With the Android SDK and JDK 17 installed, in a fresh checkout run `flutter create --platforms=android .`, `flutter pub get`, and `flutter build apk --release`. No broad storage permission is requested. iOS capacity is limited to the app container filesystem. Some mobile providers do not return ordinary paths. Linux, macOS and iOS releases are not part of CI. Windows-specific tools are not available on those platforms.

### Recorded verification

[Flutter CI run 49139262026](https://github.com/prr006/Cleansweep/actions/runs/49139262026) for `cfeef39` passed dependency resolution, format, analysis, the Ubuntu test suite (60 passed, one Windows-only skip), Windows guard tests (3 passed), Windows x64 release and Android release builds. The Windows artifact is attached to that run subject to GitHub's retention and access policies. No interactive Windows launch, real cache cleanup, or Android device test is claimed.
