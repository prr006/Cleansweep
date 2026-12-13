import 'dart:io';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' as sq;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'core.dart';
import 'cleanup_discovery.dart';
import 'file_guard.dart';
import 'windows_apps.dart';
import 'safe_operations.dart';
import 'storage_overview.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isAndroid && !Platform.isIOS) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }
  runApp(const CleanSweepApp());
}

class CleanSweepApp extends StatelessWidget {
  const CleanSweepApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
        title: 'CleanSweep',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xff73e0bd),
            brightness: Brightness.dark,
          ),
          useMaterial3: true,
          scaffoldBackgroundColor: const Color(0xff0c1114),
          cardTheme: CardThemeData(
            color: const Color(0xff151d21),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
          ),
          fontFamily: 'Roboto',
        ),
        home: const _Workspace());
  }
}

class _Workspace extends StatefulWidget {
  const _Workspace();
  @override
  State<_Workspace> createState() => _AppState();
}

class _AppState extends State<_Workspace> {
  Area? area;
  String? category;
  bool snapshots = false;
  int threshold = 100;
  bool operation = false;
  bool get locked => busy || operation;
  final areas = {
    4: Area.development,
    11: Area.browser,
    12: Area.gaming,
    13: Area.temporary
  };
  int page = 0;
  ScanResult? scan;
  bool busy = false, cancelled = false;
  String? root;
  String status = 'Choose a folder to begin a local scan';
  List<List<FoundFile>> duplicateGroups = [];
  final Set<String> selectedCleanupPaths = {};
  List<Map<String, Object?>> manualProtectionRules = [];
  final StorageInformationSource storageSource =
      PlatformStorageInformationSource();
  StorageOverview? storageOverview;
  String? storageError;
  bool storageLoading = false;
  final names = [
    'Dashboard',
    'Storage Analyzer',
    'Smart Cleanup',
    'Academic Review',
    'Development Cleanup',
    'Large Files',
    'Duplicate Finder',
    'Protected Documents',
    'Quarantine',
    'Scan History',
    'Settings',
    'Browser Cleanup',
    'Gaming Cleanup',
    'Windows & Temp',
    'Recycle Bin',
    'Activity Log',
  ];
  final icons = [
    Icons.space_dashboard,
    Icons.search,
    Icons.cleaning_services,
    Icons.school,
    Icons.code,
    Icons.insert_drive_file,
    Icons.content_copy,
    Icons.shield,
    Icons.inventory_2,
    Icons.history,
    Icons.settings,
    Icons.web,
    Icons.sports_esports,
    Icons.auto_delete_outlined,
    Icons.delete_outline,
    Icons.receipt_long,
  ];

  @override
  void initState() {
    super.initState();
    refreshStorageOverview();
    _readPreferences();
  }

  Future<void> refreshStorageOverview() async {
    if (storageLoading) return;
    setState(() {
      storageLoading = true;
      storageError = null;
    });
    try {
      final result = await storageSource.load();
      if (!mounted) return;
      setState(() {
        storageOverview = result;
        storageError = result.message;
        storageLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        storageError = 'Storage overview could not be loaded: $error';
        storageLoading = false;
      });
    }
  }

  Future<void> runScan({String? drive, Area? discovery}) async {
    if (locked) return;
    setState(() => busy = true);
    try {
      final path = discovery != null
          ? "Windows · ${discovery.name}"
          : drive ??
              await FilePicker.platform.getDirectoryPath(
                dialogTitle: 'Choose a folder CleanSweep may analyze',
              );
      if (path == null || !mounted) return;
      setState(() {
        busy = true;
        cancelled = false;
        selectedCleanupPaths.clear();
        category = null;
        area = discovery;
        page = discovery == null ? 1 : 2;
        root = path;
        scan = null;
        duplicateGroups = [];
        status = 'Scanning $path';
      });
      void progress(int n) {
        if (mounted) setState(() => status = 'Checked $n files…');
      }

      final ScanResult found;
      if (discovery == null) {
        found = await Scanner.scan(path,
            cancelled: () => cancelled, onProgress: progress);
      } else {
        found = ScanResult();
        WindowsApps? inventory;
        if (discovery != Area.temporary) {
          try {
            inventory = await WindowsApps.load();
          } catch (e) {
            found.issues
                .add(ScanIssue('Installed application lookup', e.toString()));
          }
        }
        found.files.addAll(await CleanupDiscovery().discover(
            installations: inventory,
            area: discovery,
            cancelled: () => cancelled,
            onProgress: progress,
            onIssue: found.issues.add));
        found.cancelled = cancelled;
      }
      final rules = await _fetchProtectedRules();
      if (!mounted) return;
      setState(() {
        manualProtectionRules = rules;
        scan = found;
        status = found.cancelled
            ? 'Scan cancelled · ${found.files.length} files checked'
            : 'Scan complete · ${found.files.length} files · ${found.errors} inaccessible';
      });
      await _saveScan(found, path);
    } catch (e) {
      if (mounted)
        setState(() {
          busy = false;
          status = 'Scan could not complete: $e';
        });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _saveScan(ScanResult r, String path) async {
    sq.Database? db;
    try {
      db = await SafeOperations.openDatabase();
      await SafeOperations(db, path).saveScan(r, details: snapshots);
    } catch (e) {
      if (mounted) setState(() => status += ' · History unavailable: $e');
    } finally {
      await db?.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final mobile = MediaQuery.sizeOf(context).width < 760;
    return Scaffold(
      body: SafeArea(
        child: mobile
            ? _mobile()
            : Row(
                children: [
                  _sidebar(),
                  Expanded(child: _content()),
                ],
              ),
      ),
    );
  }

  Widget _sidebar() => Container(
        width: 246,
        color: const Color(0xff101719),
        padding: const EdgeInsets.fromLTRB(14, 22, 12, 16),
        child: ListView(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(12, 2, 0, 26),
              child: Row(
                children: [
                  Icon(Icons.auto_awesome, color: Color(0xff73e0bd)),
                  SizedBox(width: 10),
                  Text(
                    'CleanSweep',
                    style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
            ...List.generate(
              names.length,
              (i) => !Platform.isWindows && i >= 11 && i <= 14
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: ListTile(
                        dense: true,
                        selected: page == i,
                        selectedTileColor: const Color(0xff20332f),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        leading: Icon(icons[i], size: 20),
                        title: Text(names[i],
                            style: const TextStyle(fontSize: 13)),
                        onTap: locked ? null : () => setState(() => page = i),
                      ),
                    ),
            ),
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                'LOCAL FIRST  ·  ALWAYS YOUR CHOICE',
                style: TextStyle(
                  fontSize: 9,
                  letterSpacing: 1,
                  color: Colors.white54,
                ),
              ),
            ),
          ],
        ),
      );
  Widget _mobile() => Column(
        children: [
          Expanded(child: _content()),
          NavigationBar(
            selectedIndex: page == 7
                ? 3
                : page == 10
                    ? 4
                    : page < 3
                        ? page
                        : 0,
            onDestinationSelected: locked
                ? null
                : (v) => setState(
                      () => page = switch (v) {
                        0 => 0,
                        1 => 1,
                        2 => 2,
                        3 => 7,
                        _ => 10,
                      },
                    ),
            destinations: const [
              NavigationDestination(
                  icon: Icon(Icons.home_outlined), label: 'Home'),
              NavigationDestination(icon: Icon(Icons.search), label: 'Analyze'),
              NavigationDestination(
                icon: Icon(Icons.cleaning_services),
                label: 'Cleanup',
              ),
              NavigationDestination(
                icon: Icon(Icons.shield_outlined),
                label: 'Protected',
              ),
              NavigationDestination(
                  icon: Icon(Icons.settings), label: 'Settings'),
            ],
          ),
        ],
      );
  Widget _content() {
    final title = names[page];
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: MediaQuery.sizeOf(context).width < 760 ? 18 : 38,
        vertical: 24,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      status,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: .57),
                      ),
                    ),
                  ],
                ),
              ),
              if (!locked)
                FilledButton.icon(
                  onPressed: runScan,
                  icon: const Icon(Icons.folder_open),
                  label: const Text('Scan a folder'),
                )
              else if (busy)
                OutlinedButton.icon(
                  onPressed: () => setState(() => cancelled = true),
                  icon: const Icon(Icons.stop),
                  label: const Text('Cancel'),
                ),
            ],
          ),
          const SizedBox(height: 14),
          if (locked) const LinearProgressIndicator(),
          const SizedBox(height: 10),
          Expanded(
              child: operation
                  ? const Center(child: Text('Verifying files…'))
                  : _pageBody()),
        ],
      ),
    );
  }

  Widget _pageBody() {
    if (page == 10) return _settings();
    if (page == 9) return _history();
    if (page == 8) return _quarantine();
    if (page == 7) return _protected();
    if (page == 15) return _records('Activity log', _rows('cleanup_history'));
    if (page == 14) return _bin();
    if (page == 0 || (page == 1 && scan == null))
      return ListView(children: [
        _storagePanel(),
        if (Platform.isWindows) _tools(),
        if (scan != null) ...[
          _summary(),
          _target(),
          FilledButton(
              onPressed: locked ? null : () => setState(() => page = 2),
              child: const Text('Review cleanup candidates'))
        ] else if (!busy)
          SizedBox(height: 410, child: _welcome())
      ]);
    if (areas.containsKey(page) && Platform.isWindows) {
      final current = areas[page]!;
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(switch (current) {
          Area.browser =>
            'Chrome, Edge, Brave & Firefox • Close browsers before scanning. Profiles and credentials are excluded.',
          Area.gaming =>
            'Steam shaders and launcher caches for Epic, Ubisoft and EA. Close games and launchers first.',
          Area.development =>
            'Gradle / Android, npm, pip, Conda and VS Code. Close IDEs and builds. Offline builds may need to download packages again.',
          Area.temporary =>
            'Windows and user temp files older than seven days, crash dumps and thumbnail analysis. Use Windows Storage for locked thumbnails.'
        }),
        const SizedBox(height: 12),
        Wrap(spacing: 12, children: [
          FilledButton.icon(
              onPressed: locked ? null : () => runScan(discovery: current),
              icon: const Icon(Icons.search),
              label: Text('Scan ${current.name} locations')),
          if (current == Area.temporary)
            OutlinedButton(
                onPressed: () => _shell('ms-settings:storagesense'),
                child: const Text('Windows Storage'))
        ]),
        const Divider(height: 28),
        Expanded(
            child: area == current && scan != null
                ? _smartCleanup()
                : page == 4 && scan != null
                    ? _developmentFiles()
                    : const Center(
                        child: Text(
                            'Scan to replace the current results. Nothing is selected automatically.')))
      ]);
    }
    if (page == 2 && scan == null && Platform.isWindows)
      return ListView(children: [_tools()]);
    if (scan == null) return _welcome();
    if (page == 2) return _smartCleanup();
    if (page == 6) return _duplicates();
    final files = scan!.files
        .where(
          (f) => switch (page) {
            3 => f.category == 'Academic' || f.safety == Safety.yellow,
            4 => f.category == 'Development',
            5 => f.size >= threshold * 1024 * 1024,
            2 => f.safety == Safety.green || f.safety == Safety.yellow,
            _ => true,
          },
        )
        .toList();
    return Column(
      children: [
        Row(children: [
          Expanded(
              child: Text(
                  '${files.length} files · ${page == 5 ? "≥ $threshold MiB" : root}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis)),
          if (scan!.errors > 0)
            TextButton(
                onPressed: () => _showIssues(),
                child: Text('${scan!.errors} issues')),
          TextButton(
              onPressed: locked ? null : () => setState(() => page = 2),
              child: const Text('Smart Cleanup'))
        ]),
        Expanded(
          child: files.isEmpty
              ? const Center(child: Text('No matching items in this scan.'))
              : ListView.builder(
                  itemCount: files.length,
                  itemBuilder: (c, i) => _fileTile(files[i]),
                ),
        ),
      ],
    );
  }

  Widget _storagePanel() {
    final overview = storageOverview;
    final volumes = overview?.volumes ?? const <StorageVolume>[];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Icon(Icons.storage, color: Color(0xff73e0bd)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Storage overview${overview == null ? '' : ' · ${overview.platform}'}',
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh storage information',
                  onPressed: storageLoading ? null : refreshStorageOverview,
                  icon: storageLoading
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh),
                ),
              ],
            ),
            if (storageLoading && overview == null)
              const LinearProgressIndicator(),
            if (storageError != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  storageError!,
                  style: const TextStyle(color: Colors.white60),
                ),
              ),
            if (overview != null && overview.hasCapacity) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 24,
                runSpacing: 8,
                children: [
                  _capacitySummary('Total reported', overview.totalBytes),
                  _capacitySummary('Used', overview.usedBytes),
                  _capacitySummary('Available', overview.availableBytes),
                ],
              ),
            ],
            if (volumes.isNotEmpty) ...[
              const Divider(height: 24),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: volumes.length,
                  separatorBuilder: (context, index) =>
                      const SizedBox(height: 14),
                  itemBuilder: (context, index) {
                    final volume = volumes[index];
                    final percent = volume.usagePercent;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                volume.identifier == volume.name
                                    ? volume.name
                                    : '${volume.identifier}   ${volume.name}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (Platform.isWindows &&
                                RegExp(r'^[A-Za-z]:$')
                                    .hasMatch(volume.identifier))
                              TextButton(
                                  onPressed: locked
                                      ? null
                                      : () => runScan(
                                          drive: '${volume.identifier}\\'),
                                  child: const Text('Scan drive')),
                            Text(
                              percent == null
                                  ? 'Capacity unavailable'
                                  : '$percent% used',
                              style: const TextStyle(color: Colors.white60),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        LinearProgressIndicator(
                          value: percent == null ? null : percent / 100,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          volume.capacityAvailable
                              ? '${formatBytes(volume.usedBytes!)} used · ${formatBytes(volume.availableBytes!)} free · ${formatBytes(volume.totalBytes!)} total${volume.fileSystem == null ? '' : ' · ${volume.fileSystem}'}'
                              : volume.error ?? 'Capacity unavailable',
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ] else if (overview != null && storageError == null)
              const Padding(
                padding: EdgeInsets.only(top: 10),
                child: Text(
                  'No accessible storage volumes were reported.',
                  style: TextStyle(color: Colors.white60),
                ),
              ),
            const Padding(
              padding: EdgeInsets.only(top: 10),
              child: Text(
                'Read-only capacity information for accessible volumes. This does not scan files or reveal inaccessible/private storage.',
                style: TextStyle(color: Colors.white38, fontSize: 11),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _capacitySummary(String label, int bytes) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: const TextStyle(color: Colors.white54, fontSize: 11)),
          Text(formatBytes(bytes),
              style: const TextStyle(fontWeight: FontWeight.w600)),
        ],
      );

  Widget _welcome() => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  color: const Color(0xff19302a),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: const Icon(
                  Icons.shield_moon_outlined,
                  size: 48,
                  color: Color(0xff73e0bd),
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                'A clearer picture of your storage',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 25, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              const Text(
                'Pick a folder and CleanSweep will scan its files on this device. Nothing is uploaded or removed. Access depends on the folder and platform permissions.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white60, height: 1.6),
              ),
              const SizedBox(height: 22),
              FilledButton.icon(
                onPressed: busy ? null : runScan,
                icon: const Icon(Icons.folder_open),
                label: const Text('Choose folder to scan'),
              ),
              const SizedBox(height: 18),
              const Text(
                'No automatic cleanup · No cloud upload · No filesystem-wide access claim',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: Colors.white38),
              ),
            ],
          ),
        ),
      );
  Widget _summary() {
    final r = scan!;
    final cat = <String, int>{};
    for (final f in r.files) {
      cat[f.category] = (cat[f.category] ?? 0) + f.size;
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.folder_copy_outlined,
                  color: Color(0xff73e0bd),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    root ?? 'Selected folder',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                Text(
                  formatBytes(r.total),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '${r.files.length} files analyzed  ·  ${r.errors} inaccessible',
              style: const TextStyle(color: Colors.white54),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: cat.entries
                  .map(
                    (e) =>
                        Chip(label: Text('${e.key} · ${formatBytes(e.value)}')),
                  )
                  .toList(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _target() => Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Row(
            children: [
              const Icon(Icons.track_changes, color: Color(0xff73e0bd)),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Review candidates',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      'Estimate of GREEN candidates only; any quarantine requires individual selection and explicit preview confirmation.',
                      style: TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                  ],
                ),
              ),
              Text(
                formatBytes(
                  scan!.files
                      .where(
                        (f) =>
                            f.safety == Safety.green &&
                            !_manuallyProtected(f.path),
                      )
                      .fold<int>(0, (a, f) => a + f.size),
                ),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
        ),
      );
  Widget _fileTile(FoundFile f) => Card(
        margin: const EdgeInsets.only(bottom: 7),
        child: ListTile(
          leading: _manuallyProtected(f.path)
              ? const Icon(Icons.shield)
              : _safetyIcon(f.safety),
          title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            '${_manuallyProtected(f.path) ? "Protected · " : ""}${f.category} · ${f.path}\n${f.reason}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11, color: Colors.white60),
          ),
          isThreeLine: true,
          trailing: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                formatBytes(f.size),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (f.safety == Safety.green)
                const Text(
                  'REVIEW',
                  style: TextStyle(fontSize: 9, color: Color(0xff73e0bd)),
                ),
            ],
          ),
          onTap: () => _details(f),
        ),
      );
  Widget _safetyIcon(Safety s) {
    final c = s == Safety.red
        ? Colors.redAccent
        : s == Safety.yellow
            ? Colors.amber
            : s == Safety.green
                ? const Color(0xff73e0bd)
                : Colors.white38;
    return CircleAvatar(
      backgroundColor: c.withValues(alpha: .15),
      child: Icon(
        s == Safety.red
            ? Icons.lock
            : s == Safety.yellow
                ? Icons.visibility_outlined
                : s == Safety.green
                    ? Icons.delete_outline
                    : Icons.help_outline,
        color: c,
        size: 20,
      ),
    );
  }

  void _details(FoundFile f) => showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        builder: (c) => Padding(
          padding: const EdgeInsets.all(24),
          child: SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  f.name,
                  style: const TextStyle(
                      fontSize: 19, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                Text(f.path, style: const TextStyle(color: Colors.white60)),
                const SizedBox(height: 10),
                Text(
                  '${formatBytes(f.size)} · ${f.category} · ${f.safety.name.toUpperCase()}',
                ),
                const SizedBox(height: 10),
                Text(f.reason),
                const SizedBox(height: 20),
                const Text(
                  'Only eligible items can be moved with Smart Cleanup. Protect important copies before continuing.',
                  style: TextStyle(color: Colors.white60),
                ),
                const SizedBox(height: 12),
                if (!_manuallyProtected(f.path))
                  TextButton.icon(
                      onPressed: locked
                          ? null
                          : () {
                              Navigator.pop(c);
                              _attempt(() => _protect(f.path, false));
                            },
                      icon: const Icon(Icons.shield),
                      label: const Text('Protect this file')),
                FilledButton(
                  onPressed: () => Navigator.pop(c),
                  child: const Text('Got it'),
                ),
              ],
            ),
          ),
        ),
      );
  Widget _smartCleanup() {
    final all = scan!.files;
    final totals = <String, int>{};
    final green = <FoundFile>[], review = <FoundFile>[];
    for (final f in all) {
      if (f.safety != Safety.green && f.safety != Safety.yellow) continue;
      final eligible = f.safety == Safety.green && !_manuallyProtected(f.path);
      totals.update(f.category, (n) => n + (eligible ? f.size : 0),
          ifAbsent: () => eligible ? f.size : 0);
      if (category != null && category != f.category) continue;
      (eligible ? green : review).add(f);
    }
    final preview =
        CleanupPreview(green, selectedCleanupPaths, _manuallyProtected);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(
          spacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            DropdownButton<String>(
                hint: const Text('All categories'),
                value: category,
                items: [
                  const DropdownMenuItem<String>(
                      value: null, child: Text('All categories')),
                  for (final e in totals.entries)
                    DropdownMenuItem(
                        value: e.key,
                        child: Text('${e.key} · ${formatBytes(e.value)}'))
                ],
                onChanged: (v) => setState(() {
                      category = v;
                      selectedCleanupPaths.clear();
                    })),
            if (scan!.errors > 0)
              TextButton(
                  onPressed: _showIssues,
                  child: Text('${scan!.errors} issues')),
            FilledButton.icon(
                onPressed: locked || preview.items.isEmpty
                    ? null
                    : () => _confirmCleanup(preview.items),
                icon: const Icon(Icons.preview),
                label: Text(
                    'Review ${preview.items.length} · ${formatBytes(preview.bytes)}'))
          ]),
      Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Text(
              '${green.length} candidates · ${review.length} review only. Quarantine keeps a local copy. Space is reclaimed only after separate permanent removal.',
              style: const TextStyle(color: Colors.white70))),
      Expanded(
          child: green.isEmpty && review.isEmpty
              ? const Center(
                  child:
                      Text('No eligible or review items found in this scan.'))
              : ListView.builder(
                  itemCount: green.length + review.length,
                  itemBuilder: (c, i) {
                    if (i >= green.length)
                      return _fileTile(review[i - green.length]);
                    final f = green[i];
                    return Card(
                        child: CheckboxListTile(
                            value: selectedCleanupPaths.contains(f.path),
                            onChanged: locked
                                ? null
                                : (v) => setState(() => v == true
                                    ? selectedCleanupPaths.add(f.path)
                                    : selectedCleanupPaths.remove(f.path)),
                            title: Text('${f.name} · ${formatBytes(f.size)}'),
                            subtitle:
                                Text('${f.category} · ${f.path}\n${f.reason}'),
                            secondary: _safetyIcon(f.safety)));
                  }))
    ]);
  }

  Future<void> _confirmCleanup(List<FoundFile> items) async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Review quarantine operation'),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${items.length} files · estimated ${formatBytes(items.fold<int>(0, (a, f) => a + f.size))}',
              ),
              const SizedBox(height: 10),
              const Text(
                'Each selected file will be moved to CleanSweep quarantine after path, type, size, timestamp, and content checks. This is reversible only while the quarantine copy remains intact.',
              ),
              const SizedBox(height: 10),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final f in items)
                      ListTile(
                        dense: true,
                        title: Text(f.name),
                        subtitle: Text(
                          '${f.path}\n${formatBytes(f.size)} · ${f.category} · ${f.safety.name.toUpperCase()}\n${f.reason}',
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Confirm quarantine'),
          ),
        ],
      ),
    );
    if (approved != true || root == null || locked) return;
    setState(() {
      busy = true;
      cancelled = false;
    });
    try {
      final db = await SafeOperations.openDatabase();
      try {
        var moved = 0;
        final succeeded = <String>{};
        final failures = <String>[];
        for (final item in items) {
          if (cancelled) break;
          if (mounted)
            setState(() => status =
                'Moving ${succeeded.length + failures.length + 1} of ${items.length}…');
          final ops =
              SafeOperations(db, item is CleanupFinding ? item.scope : root!);
          try {
            await ops.quarantine([item], confirmed: true);
            moved += item.size;
            succeeded.add(item.path);
          } catch (e) {
            failures.add('${item.path}: $e');
            await ops.logFailure(item.path, 'quarantine', e);
          }
        }
        if (mounted)
          setState(() {
            scan!.files.removeWhere((f) => succeeded.contains(f.path));
            duplicateGroups = [];
            category = null;
            selectedCleanupPaths.clear();
            status =
                '${succeeded.length} quarantined (${formatBytes(moved)}) · ${failures.length} failed · ${items.length - succeeded.length - failures.length} skipped';
          });
        if (failures.isNotEmpty && mounted)
          await showDialog<void>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('Some files were not moved'),
              content: SizedBox(
                width: 500,
                height: 300,
                child: ListView(
                  children:
                      failures.map((e) => ListTile(title: Text(e))).toList(),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c),
                  child: const Text('Close'),
                ),
              ],
            ),
          );
      } finally {
        await db.close();
      }
    } catch (e) {
      if (mounted) setState(() => status = 'Quarantine incomplete: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _protected() => FutureBuilder<List<Map<String, Object?>>>(
        future: _loadProtected(),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done)
            return const Center(child: CircularProgressIndicator());
          if (snapshot.hasError)
            return _info(
              'Protected Documents',
              'Could not load protection rules: ${snapshot.error}',
            );
          final entries = snapshot.data ?? [];
          return Column(
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Manual path rules are stored locally and always take precedence over cleanup. Automatic RED classifications remain protected even if a rule is removed.',
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _attempt(_addProtectedFile),
                    icon: const Icon(Icons.insert_drive_file),
                    label: const Text('Protect file'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: () => _attempt(_addProtectedFolder),
                    icon: const Icon(Icons.folder),
                    label: const Text('Protect folder'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'MANUAL PROTECTION RULES',
                  style: TextStyle(
                    color: Color(0xff73e0bd),
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Expanded(
                child: ListView(
                  children: [
                    if (entries.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text('No manually protected paths yet.'),
                      ),
                    for (final row in entries)
                      Card(
                        child: ListTile(
                          leading: Icon(
                            row['is_directory'] == 1
                                ? Icons.folder
                                : Icons.insert_drive_file,
                            color: const Color(0xff73e0bd),
                          ),
                          title: Text(
                            row['path'] as String,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            row['is_directory'] == 1
                                ? 'Manual rule · directory and descendants'
                                : 'Manual rule · individual file',
                          ),
                          trailing: IconButton(
                            tooltip: 'Remove manual rule',
                            icon: const Icon(Icons.remove_circle_outline),
                            onPressed: () => _attempt(
                                () => _removeProtection(row['path'] as String)),
                          ),
                        ),
                      ),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(8, 18, 8, 6),
                      child: Text(
                        'AUTOMATIC RED CLASSIFICATIONS',
                        style: TextStyle(
                          color: Colors.redAccent,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (scan == null)
                      const Padding(
                        padding: EdgeInsets.all(8),
                        child: Text(
                          'Scan a chosen folder to see items automatically classified RED.',
                        ),
                      ),
                    if (scan != null)
                      for (final f in scan!.files.where(
                        (f) => f.safety == Safety.red,
                      ))
                        Card(
                          child: ListTile(
                            leading: _safetyIcon(Safety.red),
                            title: Text(f.name),
                            subtitle: Text(
                              '${f.path}\n${f.reason}',
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                  ],
                ),
              ),
            ],
          );
        },
      );
  Future<List<Map<String, Object?>>> _fetchProtectedRules() async {
    final db = await SafeOperations.openDatabase();
    try {
      return await SafeOperations(db, '').protectedPaths();
    } finally {
      await db.close();
    }
  }

  Future<List<Map<String, Object?>>> _loadProtected() async =>
      _fetchProtectedRules();
  bool _manuallyProtected(String path) {
    final normalized = p.normalize(p.absolute(path));
    for (final rule in manualProtectionRules) {
      final protected = rule['path'] as String;
      if (p.equals(normalized, protected) ||
          (rule['is_directory'] == 1 && p.isWithin(protected, normalized)))
        return true;
    }
    return false;
  }

  Future<void> _addProtectedFile() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: 'Select a file to protect',
    );
    final path = result != null && result.files.isNotEmpty
        ? result.files.first.path
        : null;
    if (path == null) return;
    await _protect(path, false);
  }

  Future<void> _addProtectedFolder() async {
    final path = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'Select a folder to protect',
    );
    if (path == null) return;
    await _protect(path, true);
  }

  Future<void> _protect(String path, bool directory) async {
    final db = await SafeOperations.openDatabase();
    try {
      await SafeOperations(db, '').protectPath(path, directory: directory);
    } finally {
      await db.close();
    }
    if (mounted)
      setState(
        () => manualProtectionRules.add({
          'path': p.normalize(p.absolute(path)),
          'is_directory': directory ? 1 : 0,
        }),
      );
  }

  Future<void> _removeProtection(String path) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Remove manual protection?'),
        content: Text(
          'Remove this manual rule for $path? Automatic RED classifications are never overridden.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Keep protected'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Remove rule'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final db = await SafeOperations.openDatabase();
    try {
      await SafeOperations(db, '').removeProtection(path);
    } finally {
      await db.close();
    }
    if (mounted)
      setState(
        () => manualProtectionRules.removeWhere(
          (r) => r['path'] == p.normalize(p.absolute(path)),
        ),
      );
  }

  Widget _quarantine() => FutureBuilder<List<Map<String, Object?>>>(
        future: _loadQuarantine(),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done)
            return const Center(child: CircularProgressIndicator());
          if (snapshot.hasError)
            return _info(
              'Quarantine',
              'Could not load local records: ${snapshot.error}',
            );
          final entries = snapshot.data ?? [];
          if (entries.isEmpty)
            return _info(
              'Quarantine',
              'Quarantine is empty. Only explicitly confirmed GREEN individual files can be moved here.',
            );
          return ListView(
            children: [
              const Padding(
                padding: EdgeInsets.all(8),
                child: Text(
                  'Files remain on this device in CleanSweep-managed quarantine. Integrity is verified during restore. Interrupted items are shown and need attention.',
                ),
              ),
              for (final row in entries)
                Card(
                  child: ListTile(
                    leading: Icon(
                      row['state'] == 'quarantined'
                          ? Icons.inventory_2
                          : Icons.warning_amber_rounded,
                      color: row['state'] == 'quarantined'
                          ? const Color(0xff73e0bd)
                          : Colors.amber,
                    ),
                    title: Text(p.basename(row['original'] as String)),
                    subtitle: Text(
                      '${row['original']}\n${formatBytes((row['bytes'] as num).toInt())} · ${row['state']} · ${row['created']}\n${_recoveryMessage(row['state'])}',
                    ),
                    isThreeLine: true,
                    trailing: row['state'] == 'quarantined'
                        ? Wrap(children: [
                            IconButton(
                                tooltip: 'Restore',
                                onPressed:
                                    locked ? null : () => _manage(row, false),
                                icon: const Icon(Icons.restore)),
                            IconButton(
                                tooltip: 'Permanently remove',
                                onPressed:
                                    locked ? null : () => _manage(row, true),
                                icon: const Icon(Icons.delete_forever_outlined,
                                    color: Colors.redAccent))
                          ])
                        : null,
                  ),
                ),
            ],
          );
        },
      );
  String _recoveryMessage(Object? value) => switch (value) {
        'quarantined' =>
          'Verified quarantine copy; Restore is available after confirmation.',
        'interrupted_duplicate' =>
          'Both original and quarantine copies match. Neither was removed; compare manually.',
        'source_changed_copy_verified' =>
          'Quarantine copy matches the saved hash, but the original changed. Keep both and review.',
        'failed_source_preserved' =>
          'Original still matches; quarantine copy is absent. No file was moved.',
        'interrupted_copy_corrupt' =>
          'A copy is corrupt or incomplete. Preserve all available files; do not retry automatically.',
        'restore_duplicate' =>
          'Both restore and quarantine copies match. Neither was removed; review manually.',
        'restore_target_unverified_source_safe' =>
          'Quarantine copy is valid, but the existing restore destination differs. It was not overwritten.',
        'restore_copy_corrupt' =>
          'Restore copy failed verification; quarantine copy and destination were preserved for review.',
        'recovery_required' =>
          'State is ambiguous or both copies are unavailable. Manual recovery is required.',
        'invalid_metadata_or_inaccessible' =>
          'Metadata is invalid or a path is inaccessible. No file operation was performed.',
        'quarantine_missing' =>
          'Quarantine copy is missing. Check the original path and backups; no recovery is claimed.',
        'quarantine_corrupt' =>
          'Quarantine content failed integrity verification. Do not restore or remove it.',
        'quarantine_missing_source_available' =>
          'Quarantine copy is missing, but original content verifies. Keep the original.',
        'restored' => 'Restore completed and the original content verifies.',
        'removed' => 'Quarantine copy was explicitly removed.',
        'interrupted' =>
          'Operation was interrupted; reconciliation will inspect both locations.',
        'moving' =>
          'Quarantine operation had not reached a recorded final state.',
        'restoring' =>
          'Restore operation had not reached a recorded final state.',
        'restore_interrupted' =>
          'Restore was interrupted; reconciliation will inspect both locations.',
        _ => 'Unrecognized state. Preserve files and request manual review.',
      };

  Future<List<Map<String, Object?>>> _loadQuarantine() async {
    final db = await SafeOperations.openDatabase();
    try {
      final ops = SafeOperations(db, '');
      await ops.reconcileInterrupted();
      return await ops.quarantineEntries();
    } finally {
      await db.close();
    }
  }

  Future<void> _attempt(Future<void> Function() task) async {
    try {
      await task();
    } catch (e) {
      if (mounted) setState(() => status = 'Operation not completed: $e');
    }
  }

  Future<void> _manage(Map<String, Object?> row, bool remove) async {
    final id = row['id'] as int;
    final original = row['original'] as String;
    final action = remove ? 'Permanently remove' : 'Restore';
    final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                title: Text('$action file?'),
                scrollable: true,
                content: Text(
                    '$original\n${formatBytes(row['bytes'] as int)}\n\n${remove ? "This destroys the quarantine copy without using the Recycle Bin. You cannot undo this action." : "Restore to the original location. Existing files will not be replaced."}'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      child: Text(action))
                ]));
    if (yes != true || locked || !mounted) return;
    setState(() => operation = true);
    await _attempt(() async {
      final db = await SafeOperations.openDatabase();
      final ops = SafeOperations(db, p.dirname(original));
      try {
        if (remove) {
          await ops.permanentlyRemove(id, confirmed: true);
        } else {
          await ops.restore(id);
        }
        if (mounted)
          setState(() => status = remove
              ? 'Removed ${formatBytes(row['bytes'] as int)} from quarantine'
              : 'File restored and verified');
      } catch (e) {
        await ops.logFailure(original, action, e);
        rethrow;
      } finally {
        await db.close();
      }
    });
    if (mounted) {
      setState(() => operation = false);
      refreshStorageOverview();
    }
  }

  Future<List<Map<String, Object?>>> _rows(String table, {int? scanId}) async {
    final db = await SafeOperations.openDatabase();
    try {
      return await db.query(table,
          where: scanId == null ? null : 'scan_id=?',
          whereArgs: scanId == null ? null : [scanId],
          orderBy: table == 'cleanup_history' ? 'id DESC' : null,
          limit: 1000);
    } finally {
      await db.close();
    }
  }

  Future<void> _readPreferences() => _attempt(() async {
        final prefs = await _rows('preferences');
        if (mounted)
          setState(() {
            for (final pref in prefs) {
              if (pref['name'] == 'snapshots') snapshots = pref['value'] == 1;
              if (pref['name'] == 'large' &&
                  [50, 100, 500, 1024].contains(pref['value']))
                threshold = pref['value'] as int;
            }
          });
      });
  Future<void> _pref(String key, int value) => _attempt(() async {
        final db = await SafeOperations.openDatabase();
        try {
          await db.insert('preferences', {'name': key, 'value': value},
              conflictAlgorithm: ConflictAlgorithm.replace);
        } finally {
          await db.close();
        }
        await _readPreferences();
      });
  Widget _settings() => ListView(children: [
        Card(
            child: SwitchListTile(
                title: const Text('Remember previous results'),
                subtitle: const Text(
                    'Save file paths and metadata for up to 1,000 largest files per scan. Summaries are always saved locally.'),
                value: snapshots,
                onChanged: (v) => _pref('snapshots', v ? 1 : 0))),
        Card(
            child: ListTile(
                title: const Text('Large file threshold'),
                trailing: DropdownButton<int>(
                    value: threshold,
                    items: [
                      for (final size in [50, 100, 500, 1024])
                        DropdownMenuItem(value: size, child: Text('$size MiB'))
                    ],
                    onChanged: (v) {
                      if (v != null) _pref('large', v);
                    }))),
        Wrap(children: [
          for (final i in [5, 6, 8, 9, 15])
            TextButton(
                onPressed: () => setState(() => page = i),
                child: Text(names[i]))
        ]),
        _info('CleanSweep 1.0.0 · ${Platform.operatingSystem}',
            'Local SQLite storage · No telemetry, uploads or scheduled deletion. Only select caches you recognize. Quarantine is not a backup. Access is limited by your current account. Review protected paths and activity regularly.')
      ]);

  Widget _tools() => Card(
      child: Padding(
          padding: const EdgeInsets.all(20),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Windows cleanup',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 18)),
            const SizedBox(height: 10),
            Wrap(spacing: 10, runSpacing: 10, children: [
              for (final i in [13, 11, 4, 12, 14])
                OutlinedButton.icon(
                    onPressed: locked ? null : () => setState(() => page = i),
                    icon: Icon(icons[i]),
                    label: Text(names[i]))
            ])
          ])));
  Widget _developmentFiles() {
    final files =
        scan!.files.where((f) => f.category == 'Development').toList();
    return ListView.builder(
        itemCount: files.length, itemBuilder: (c, i) => _fileTile(files[i]));
  }

  Future<void> _shell(String location) => _attempt(() async {
        await Process.start(windowsTool('explorer.exe'), [location],
            mode: ProcessStartMode.detached);
      });
  Widget _bin() =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text(
            'Review only. Windows manages deletion and restoration. Check personal files in Explorer before deciding.'),
        Wrap(children: [
          TextButton.icon(
              onPressed: () => _shell('shell:RecycleBinFolder'),
              icon: const Icon(Icons.open_in_new),
              label: const Text('Open Recycle Bin')),
          IconButton(
              onPressed: () => setState(() {}),
              tooltip: 'Refresh',
              icon: const Icon(Icons.refresh))
        ]),
        Expanded(child: _records('Recycle Bin', recycleInventory()))
      ]);
  void _showIssues() {
    final issues = scan!.issues;
    showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
                title: const Text('Skipped during scan'),
                content: SizedBox(
                    width: 560,
                    height: 400,
                    child: ListView.builder(
                        itemCount: issues.length,
                        itemBuilder: (c, i) => ListTile(
                            title: Text(issues[i].path),
                            subtitle: Text(issues[i].message)))),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('Close'))
                ]));
  }

  void _snapshot(int id) => showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
              title: const Text('Saved results · read only'),
              content: SizedBox(
                  width: 660,
                  height: 440,
                  child: _records('Snapshot', _rows('snapshots', scanId: id))),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: const Text('Close'))
              ]));
  Widget _records(String title, Future<List<Map<String, Object?>>> rows) =>
      FutureBuilder<List<Map<String, Object?>>>(
          future: rows,
          builder: (c, snap) {
            if (snap.hasError) return _info(title, '${snap.error}');
            final data = snap.data;
            if (data == null)
              return const Center(child: CircularProgressIndicator());
            if (data.isEmpty)
              return Center(
                  child: Text(title == 'Snapshot'
                      ? 'No saved details. Enable previous results in Settings for future scans.'
                      : 'No entries.'));
            return ListView.builder(
                itemCount: data.length,
                itemBuilder: (c, i) {
                  final row = data[i];
                  final bytes = row['bytes'] ?? row['size'];
                  return Card(
                      child: ListTile(
                          title: Text('${row['path'] ?? row['name']}'),
                          subtitle: Text(row.containsKey('action')
                              ? '${row['at']} · ${row['action']} → ${row['result']}'
                              : '${bytes is int ? formatBytes(bytes) : "Size unknown"} · ${row['category'] ?? row['folder'] ?? ""} ${row['safety'] ?? ""} ${row['modified'] ?? ""}')));
                });
          });
  Widget _info(String title, String text) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    title == 'Protected Documents'
                        ? Icons.shield_outlined
                        : Icons.info_outline,
                    color: const Color(0xff73e0bd),
                    size: 32,
                  ),
                  const SizedBox(height: 18),
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    text,
                    style: const TextStyle(height: 1.6, color: Colors.white70),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
  Widget _duplicates() {
    final candidates = duplicateGroups;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'Candidates are grouped by size and verified with streaming SHA-256. Protected files remain marked; no deletion is available.',
                ),
              ),
              FilledButton.icon(
                onPressed: busy
                    ? null
                    : () async {
                        setState(() {
                          busy = true;
                          cancelled = false;
                          duplicateGroups = [];
                        });
                        try {
                          final groups = await findDuplicates(
                            scan!.files,
                            cancelled: () => cancelled,
                          );
                          if (mounted)
                            setState(() {
                              duplicateGroups = groups;
                              busy = false;
                              status =
                                  '${groups.length} verified groups · ${groups.fold<int>(0, (n, g) => n + g.length)} files';
                            });
                        } catch (e) {
                          if (mounted)
                            setState(() {
                              busy = false;
                              status = e is ScanCancelled
                                  ? 'Verification cancelled'
                                  : 'Duplicate verification failed: $e';
                            });
                        }
                      },
                icon: const Icon(Icons.fingerprint),
                label: const Text('Verify duplicates'),
              ),
            ],
          ),
        ),
        Expanded(
          child: candidates.isEmpty
              ? const Center(
                  child: Text(
                    'No verified duplicate groups yet. Select Verify duplicates.',
                  ),
                )
              : ListView.builder(
                  itemCount: candidates.length,
                  itemBuilder: (c, i) {
                    final group = candidates[i];
                    return Card(
                        child: ExpansionTile(
                            title: Text(
                                'Group ${i + 1} · ${group.length} identical files · ${formatBytes(group.first.size)} each'),
                            subtitle: Text(
                                'Up to ${formatBytes((group.length - 1) * group.first.size)} repeated · select a row to protect it'),
                            children: group.map(_fileTile).toList()));
                  }),
        ),
      ],
    );
  }

  Widget _history() => FutureBuilder<List<Map<String, Object?>>>(
        future: _loadHistory(),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done)
            return const Center(child: CircularProgressIndicator());
          if (snapshot.hasError)
            return _info(
              'Scan history',
              'Local SQLite history is unavailable: ${snapshot.error}',
            );
          final rows = snapshot.data ?? [];
          return Column(
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Local scan summaries · scanned files are never modified by clearing history',
                    ),
                  ),
                  TextButton.icon(
                    onPressed:
                        rows.isEmpty ? null : () => _attempt(_clearScanHistory),
                    icon: const Icon(Icons.delete_sweep),
                    label: const Text('Clear history'),
                  ),
                ],
              ),
              Expanded(
                child: rows.isEmpty
                    ? const Center(
                        child: Text('No scans have been recorded yet.'))
                    : ListView(
                        children: [
                          for (final row in rows)
                            Card(
                              child: ListTile(
                                onTap: () => _snapshot(row['id'] as int),
                                leading: Icon(
                                  row['status'] == 'cancelled'
                                      ? Icons.pause_circle_outline
                                      : Icons.history,
                                ),
                                title: Text(
                                  row['root'] as String? ?? 'Unknown location',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  '${row['at']} · ${row['files']} files · ${formatBytes((row['bytes'] as num?)?.toInt() ?? 0)} · ${row['errors']} inaccessible · ${row['status']}',
                                ),
                                isThreeLine: true,
                              ),
                            ),
                        ],
                      ),
              ),
            ],
          );
        },
      );
  Future<List<Map<String, Object?>>> _loadHistory() async {
    final db = await SafeOperations.openDatabase();
    try {
      return await db.query('scans', orderBy: 'id DESC', limit: 100);
    } finally {
      await db.close();
    }
  }

  Future<void> _clearScanHistory() async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Clear scan history?'),
        content: const Text(
          'Remove local summaries and saved results? Files and activity logs are not changed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Clear history'),
          ),
        ],
      ),
    );
    if (approved != true) return;
    final db = await SafeOperations.openDatabase();
    try {
      await SafeOperations(db, '').clearScanHistory();
    } finally {
      await db.close();
    }
    if (mounted) setState(() {});
  }
}
