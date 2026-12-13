import 'package:flutter/material.dart';
import 'core.dart';

/// Only the frozen list in the accepted dialog can reach [onConfirmed].
class CleanupPanel extends StatefulWidget {
  const CleanupPanel(
      {super.key,
      required this.files,
      required this.protected,
      required this.reviewTile,
      required this.onConfirmed,
      this.issues});
  final List<FoundFile> files;
  final bool Function(String path) protected;
  final Widget Function(FoundFile file) reviewTile;
  final Future<void> Function(List<FoundFile> items) onConfirmed;
  final Widget? issues;
  @override
  State<CleanupPanel> createState() => _CleanupPanelState();
}

class _CleanupPanelState extends State<CleanupPanel> {
  final _selection = <String, FoundFile>{};
  final _categories = <String, int>{};
  final _eligible = <FoundFile>[];
  final _review = <FoundFile>[];
  String? _category;
  @override
  void initState() {
    super.initState();
    _index();
  }

  @override
  void didUpdateWidget(CleanupPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _index();
  }

  void _index() {
    _categories.clear();
    _eligible.clear();
    _review.clear();
    for (final f in widget.files) {
      if (f.safety != Safety.green && f.safety != Safety.yellow) continue;
      final ok = f.safety == Safety.green && !widget.protected(f.path);
      _categories[f.category] =
          (_categories[f.category] ?? 0) + (ok ? f.size : 0);
      if (_category == null || _category == f.category)
        (ok ? _eligible : _review).add(f);
    }
    if (_category != null && !_categories.containsKey(_category)) {
      _category = null;
      _selection.clear();
      _index();
    }
  }

  Future<void> _confirm(CleanupPreview preview) async {
    final approved = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: const Text('Review quarantine operation'),
                content: SizedBox(
                    width: 540,
                    height: 380,
                    child: ListView.builder(
                        itemCount: preview.items.length + 1,
                        itemBuilder: (c, i) {
                          if (i == 0)
                            return Text(
                                '${preview.items.length} files · ${formatBytes(preview.bytes)} to move\n\nEach original is removed only after its quarantine copy verifies. This needs space for a local copy. Quarantine does not permanently free space.');
                          final f = preview.items[i - 1];
                          return ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(f.name),
                              subtitle: SelectableText(
                                  '${f.path}\n${formatBytes(f.size)} · ${f.category} · ${f.safety.name.toUpperCase()}\n${f.reason}'));
                        })),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Confirm quarantine'))
                ]));
    if (!mounted || approved != true) return;
    setState(_selection.clear);
    await widget.onConfirmed(preview.items);
  }

  @override
  Widget build(BuildContext context) {
    final preview = CleanupPreview(
        _selection.values, _selection.keys.toSet(), widget.protected);
    final bytes = _category == null
        ? _categories.values.fold<int>(0, (a, b) => a + b)
        : _categories[_category]!;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(
          spacing: 12,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            DropdownButton<String>(
                value: _category,
                hint: const Text('All categories'),
                items: [
                  const DropdownMenuItem<String>(
                      value: null, child: Text('All categories')),
                  for (final e in _categories.entries)
                    DropdownMenuItem(value: e.key, child: Text(e.key))
                ],
                onChanged: (value) => setState(() {
                      _category = value;
                      _selection.clear();
                      _index();
                    })),
            if (widget.issues != null) widget.issues!,
            FilledButton.icon(
                onPressed:
                    preview.items.isEmpty ? null : () => _confirm(preview),
                icon: const Icon(Icons.preview),
                label: Text(
                    'Review ${preview.items.length} · ${formatBytes(preview.bytes)}'))
          ]),
      Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Text(
              '${_eligible.length} candidates · ${formatBytes(bytes)} potential after permanent removal · ${_review.length} review only. Nothing is preselected.',
              style: const TextStyle(color: Colors.white70))),
      Expanded(
          child: _eligible.isEmpty && _review.isEmpty
              ? const Center(
                  child:
                      Text('No eligible or review items found in this scan.'))
              : ListView.builder(
                  itemCount: _eligible.length + _review.length,
                  itemBuilder: (c, i) {
                    if (i >= _eligible.length)
                      return widget.reviewTile(_review[i - _eligible.length]);
                    final f = _eligible[i];
                    return Card(
                        child: CheckboxListTile(
                            value: _selection.containsKey(f.path),
                            onChanged: (v) => setState(() {
                                  if (v == true) {
                                    _selection[f.path] = f;
                                  } else {
                                    _selection.remove(f.path);
                                  }
                                }),
                            title: Text('${f.name} · ${formatBytes(f.size)}'),
                            subtitle: Text(
                                '${f.category} · ${f.path}\n${f.reason}')));
                  }))
    ]);
  }
}
