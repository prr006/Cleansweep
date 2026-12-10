# CleanSweep

CleanSweep is a local-first Flutter storage analyzer. This branch preserves the current dark Material 3 application and provides user-selected folder scanning, conservative classifications, streaming SHA-256 duplicate verification, local SQLite scan history, manual protected-path rules, and explicitly confirmed quarantine/restore for individual GREEN candidates.

## Verified functionality in source

- User-selected directory traversal, cancellation checks, entry-level error reporting, and no-follow listing for link entries.
- Manual file/directory protection rules stored in SQLite; Smart Cleanup excludes protected descendants and automatic RED/UNKNOWN/YELLOW items.
- The user selects GREEN candidates individually, sees a full path/size/category/classification/reason preview, and explicitly confirms a quarantine operation. No automatic or permanent deletion is exposed in the UI.
- Quarantine copies to an app-managed directory with exclusive destination creation, verifies SHA-256, rechecks the source, and removes the source only after the copy is verified. Restore verifies the quarantine content and refuses destination conflicts. Existing copies are preserved when an operation is uncertain.
- Quarantine history exposes incomplete and missing/corrupt-file states. A non-destructive reconciliation pass checks filesystem state and updates metadata; it never removes files.
- Scan history records the selected folder, timestamp, file count, total bytes, inaccessible-entry count, and completion/cancellation status. Clearing it deletes summaries only.

These statements describe implementation, not a verified production build. Flutter tooling was unavailable in this workspace; exact command results appear below.

## Database schema and migrations

SQLite schema version 3 is initialized by `SafeOperations.openDatabase`:

- `scans`: folder, timestamp, file/byte/error totals, status.
- `protected_paths`: manually protected file/directory paths.
- `quarantine`: original/stored paths, byte count, SHA-256, timestamps, state.
- `cleanup_history`: reserved operation-history table.

Fresh databases create version 3. Migration 1→2 creates the protection/quarantine/history tables without dropping `scans`; migration 2→3 adds `scans.status` with a `completed` default. Migration tests use temporary SQLite files and assert old scan rows persist. Schema upgrades are versioned; no migration intentionally clears existing records.

## Quarantine recovery states

Every reconciliation rechecks all nonterminal records (all states except `restored` and `removed`), including earlier ambiguous states. It hashes available regular-file copies and never deletes either copy or chooses between two matching copies.

- `quarantined`: stored copy verified; Restore may be offered after destination checks.
- `interrupted_duplicate` / `restore_duplicate`: both copies match; neither is removed and manual comparison is required.
- `source_changed_copy_verified`: quarantine copy matches, but source differs; retain both.
- `failed_source_preserved`: original matches and no quarantine copy exists.
- `interrupted_copy_corrupt` / `restore_copy_corrupt` / `quarantine_corrupt`: at least one stored copy is unverified; retain evidence and do not retry destructive steps.
- `restore_target_unverified_source_safe`: stored copy verifies but original destination differs; no overwrite.
- `quarantine_missing`, `quarantine_missing_source_available`: storage copy is absent; original may or may not verify. No recovery is claimed.
- `recovery_required`, `invalid_metadata_or_inaccessible`: state/path is ambiguous, invalid, or inaccessible; manual recovery is required.
- `restored` and `removed` are terminal operation outcomes and are not reprocessed.

Reconciliation is observational and updates only SQLite state. It cannot reconstruct data if all usable copies are absent or damaged. OS Trash/Recycle Bin integration is not implemented. Never treat a missing/corrupt/ambiguous state as a successful restore.

## Windows and platform limitations

The Windows desktop build is verified in CI on `windows-2022` with Visual Studio 2022. The read-only storage overview queries volumes exposed by Windows `Get-Volume`; access failures are shown as unavailable. Linux and macOS capacity queries use mounted-filesystem output from `df`; the Linux output includes its reported filesystem type, while macOS filesystem type is left unavailable. The Linux/macOS application builds are not currently part of CI.

Android capacity is obtained from `StatFs` for app-private and app-specific external-storage directories returned by the platform. It does not request broad storage permissions and does not claim to enumerate inaccessible storage. iOS reports the FileManager capacity for the app container's filesystem only. Document-picker selections are not yet used as additional volume probes, and iOS builds are not currently part of CI. Platform-reported volume lists and capacities can change as mounts or removable media disconnect; unavailable values are reported rather than inferred.

Storage queries read OS volume metadata only. They do not traverse directories or follow symlinks. The scanner and operation guard reject links that Dart reports as symbolic links. Dart's path-based APIs do **not** provide complete protection against hostile concurrent path replacement; junctions/reparse points may not be consistently exposed as links, and native handle-relative Windows APIs would be needed for a complete guarantee. Locked files and permission-denied paths are reported as failures; they are not forcibly removed.

No OS volume/capacity APIs, native trash integration, MediaStore/Files provider integration, browser/game cleanup, OCR, or filesystem-wide scanning are implemented. Mobile access remains limited to picker grants and platform sandbox rules. Some mobile document providers do not expose ordinary file paths, so they may not work with the current path-based scanner/quarantine.

GREEN remains heuristic, not proof of disposability: currently temporary-suffix files in recognized temporary/cache subtrees. This rule does not use age or size alone. Human review and the confirmation preview remain required. Filename/path safety rules can miss sensitive content.

## CI and supported build jobs

`.github/workflows/flutter.yml` uses the maintained `subosito/flutter-action@v2` with Flutter 3.35.7 on the stable channel. It defines separate format/analyze/test, Windows desktop, and Android APK jobs. The Windows and Android jobs generate the missing platform runner scaffolding in their isolated CI workspaces before building. A workflow file is not evidence of a successful run; see actual run status below and the commit checks in GitHub.

## Development and actual verification in this workspace

Requires Flutter 3.27+ with its bundled Dart SDK and relevant platform toolchains. Supported CI build targets currently are Windows desktop and Android APK only; other targets remain unverified.

Commands attempted on 2026-12-10:

- `flutter pub get` — **not run**: shell reported `flutter: command not found`.
- `flutter analyze` — **not run**: shell reported `flutter: command not found`.
- `flutter test` — **not run**: shell reported `flutter: command not found`.
- `flutter build windows` — **not run**: shell reported `flutter: command not found`.
- `flutter build apk` — **not run**: shell reported `flutter: command not found`.

Tests have been added for scanner/classifier behavior, streaming hash/duplicates, SQLite initialization and migrations, quarantine/restore, copy conflicts, integrity failures, manual protection, path boundaries, and recovery states. They must be run in a Flutter-equipped CI/development environment before release. No successful compilation, analyzer, test, or platform build is claimed.

All scan and quarantine metadata remains local. The app stores no file contents in SQLite, uses no telemetry, account, external AI, or cloud upload.
