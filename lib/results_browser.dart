import 'package:flutter/material.dart';
import 'core.dart';

/// Filters are local to the current results; searching doesn't restart scans.
class ResultsBrowser extends StatefulWidget {
  const ResultsBrowser(
      {super.key,
      required this.files,
      required this.tile,
      required this.location,
      required this.actions});
  final List<FoundFile> files;
  final Widget Function(FoundFile item) tile;
  final String location;
  final List<Widget> actions;
  @override
  State<ResultsBrowser> createState() => _ResultsBrowserState();
}

class _ResultsBrowserState extends State<ResultsBrowser> {
  String _query = '';
  String? _category;
  late List<String> _categories;
  @override
  void initState() {
    super.initState();
    _index();
  }

  @override
  void didUpdateWidget(ResultsBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    _index();
  }

  void _index() {
    _categories = widget.files.map((f) => f.category).toSet().toList()..sort();
    if (!_categories.contains(_category)) _category = null;
  }

  @override
  Widget build(BuildContext context) {
    final shown = _query.isEmpty && _category == null
        ? widget.files
        : widget.files
            .where((f) =>
                (_category == null || f.category == _category) &&
                (_query.isEmpty || f.path.toLowerCase().contains(_query)))
            .toList();
    return Column(children: [
      Row(children: [
        Expanded(
            child: TextField(
                onSubmitted: (v) =>
                    setState(() => _query = v.trim().toLowerCase()),
                decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: 'Name, folder or extension · Enter',
                    isDense: true,
                    border: const OutlineInputBorder(),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            onPressed: () {
                              _controller.clear();
                              setState(() => _query = '');
                            },
                            icon: const Icon(Icons.clear))),
                controller: _controller)),
        const SizedBox(width: 12),
        Flexible(
            child: DropdownButton<String>(
                isExpanded: true,
                value: _category,
                hint: const Text('All types'),
                items: [
                  const DropdownMenuItem<String>(
                      value: null, child: Text('All types')),
                  for (final cat in _categories)
                    DropdownMenuItem(
                        value: cat,
                        child: Text(cat, overflow: TextOverflow.ellipsis))
                ],
                onChanged: (v) => setState(() => _category = v)))
      ]),
      Row(children: [
        Expanded(
            child: Text(
                '${shown.length} files · ${formatBytes(shown.fold<int>(0, (n, f) => n + f.size))} · ${widget.location}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis)),
        ...widget.actions
      ]),
      Expanded(
          child: shown.isEmpty
              ? const Center(child: Text('No matching items in this scan.'))
              : ListView.builder(
                  itemCount: shown.length,
                  itemBuilder: (c, i) => widget.tile(shown[i])))
    ]);
  }

  final _controller = TextEditingController();
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
}
