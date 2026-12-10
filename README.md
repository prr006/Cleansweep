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

## Quarantine recovery limits

Reconciliation recognizes interrupted copy/move/restore states and verifies available copies without deleting either. Ambiguous/corrupt records remain flagged for review. It cannot reconstruct data if both original and quarantine copies are absent or damaged, and it does not automatically decide which of two valid copies to remove. OS Trash/Recycle Bin integration is not implemented. Never treat a `recovery_required`, `interrupted_*`, `*_corrupt`, `*_missing`, or invalid-metadata state as a completed cleanup.

## Windows and platform limitations

Windows is not yet verified here. Path comparisons are case-insensitive in the service on Windows and use normalized path boundaries, including drive/UNC handling where Dart's `path` implementation provides it. The scanner and operation guard reject links that Dart reports as symbolic links. Dart's path-based APIs do **not** provide complete protection against hostile concurrent path replacement; junctions/reparse points may not be consistently exposed as links, and native handle-relative Windows APIs would be needed for a complete guarantee. Locked files and permission-denied paths are reported as failures; they are not forcibly removed.

No OS volume/capacity APIs, native trash integration, MediaStore/Files provider integration, browser/game cleanup, OCR, or filesystem-wide scanning are implemented. Mobile access remains limited to picker grants and platform sandbox rules. Some mobile document providers do not expose ordinary file paths, so they may not work with the current path-based scanner/quarantine.

GREEN remains heuristic, not proof of disposability: currently temporary-suffix files in recognized temporary/cache subtrees. This rule does not use age or size alone. Human review and the confirmation preview remain required. Filename/path safety rules can miss sensitive content.

## Development and actual verification in this workspace

Requires Flutter 3.27+ with its bundled Dart SDK and relevant platform toolchains.

Commands attempted on 2026-12-10:

- `flutter pub get` — **not run**: shell reported `flutter: command not found`.
- `flutter analyze` — **not run**: shell reported `flutter: command not found`.
- `flutter test` — **not run**: shell reported `flutter: command not found`.
- `flutter build windows` — **not run**: shell reported `flutter: command not found`.
- `flutter build apk` — **not run**: shell reported `flutter: command not found`.

Tests have been added for scanner/classifier behavior, streaming hash/duplicates, SQLite initialization and migrations, quarantine/restore, copy conflicts, integrity failures, manual protection, path boundaries, and recovery states. They must be run in a Flutter-equipped CI/development environment before release. No successful compilation, analyzer, test, or platform build is claimed.

All scan and quarantine metadata remains local. The app stores no file contents in SQLite, uses no telemetry, account, external AI, or cloud upload.
