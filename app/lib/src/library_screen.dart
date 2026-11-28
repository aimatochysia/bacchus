// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'core/store.dart';
import 'files.dart';

/// Opens a history entry or bookmark. [query] is set for saved searches,
/// which are searched again rather than loaded by URL.
typedef OpenPage = void Function(String url, String? query);

void _snack(BuildContext context, String text) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
}

String _when(DateTime t) {
  final now = DateTime.now();
  final d = now.difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1 && now.day == t.day) {
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }
  return '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
}

class _Unavailable extends StatelessWidget {
  const _Unavailable();
  @override
  Widget build(BuildContext context) => const Center(
    child: Padding(
      padding: EdgeInsets.all(24),
      child: Text(
        'The encrypted store could not be opened, so nothing is saved.',
        textAlign: TextAlign.center,
      ),
    ),
  );
}

/// Encrypted history, newest first, with search.
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key, required this.store, required this.onOpen});
  final Store? store;
  final OpenPage onOpen;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  String _search = '';
  List<Visit> _visits = const [];

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    try {
      _visits =
          widget.store?.history(search: _search.isEmpty ? null : _search) ??
          const [];
    } on Object catch (e) {
      _visits = const [];
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _snack(context, 'History: $e'),
      );
    }
    setState(() {});
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Clear all history?'),
        content: const Text(
          'This removes every visited page and saved search.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    widget.store?.clearHistory();
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    return Scaffold(
      appBar: AppBar(
        title: const Text('History'),
        actions: [
          if (store != null)
            IconButton(
              tooltip: 'Clear history',
              onPressed: _visits.isEmpty && _search.isEmpty ? null : _clear,
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
        ],
      ),
      body: store == null
          ? const _Unavailable()
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                  child: TextField(
                    decoration: const InputDecoration(
                      hintText: 'Search history',
                      prefixIcon: Icon(Icons.search),
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    onChanged: (v) {
                      _search = v.trim();
                      _reload();
                    },
                  ),
                ),
                Expanded(
                  child: _visits.isEmpty
                      ? const Center(child: Text('Nothing here yet.'))
                      : ListView.builder(
                          itemCount: _visits.length,
                          itemBuilder: (context, i) {
                            final v = _visits[i];
                            return Dismissible(
                              key: ValueKey(v.id),
                              direction: DismissDirection.endToStart,
                              background: Container(
                                color: Theme.of(context)
                                    .colorScheme
                                    .errorContainer,
                                alignment: Alignment.centerRight,
                                padding: const EdgeInsets.only(right: 16),
                                child: const Icon(Icons.delete_outline),
                              ),
                              onDismissed: (_) {
                                store.deleteVisit(v.id);
                                _visits = List.of(_visits)..removeAt(i);
                                setState(() {});
                              },
                              child: ListTile(
                                leading: Icon(
                                  v.query != null ? Icons.search : Icons.public,
                                ),
                                title: Text(
                                  v.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  '${_when(v.time)}  ·  ${Uri.tryParse(v.url)?.host ?? v.url}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onTap: () {
                                  Navigator.pop(context);
                                  widget.onOpen(v.url, v.query);
                                },
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }
}

/// Encrypted bookmarks with HTML import/export.
class BookmarksScreen extends StatefulWidget {
  const BookmarksScreen({super.key, required this.store, required this.onOpen});
  final Store? store;
  final OpenPage onOpen;

  @override
  State<BookmarksScreen> createState() => _BookmarksScreenState();
}

class _BookmarksScreenState extends State<BookmarksScreen> {
  List<Bookmark> _items = const [];

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    try {
      _items = widget.store?.bookmarks() ?? const [];
    } on Object {
      _items = const [];
    }
    setState(() {});
  }

  Future<void> _rename(Bookmark b) async {
    final ctl = TextEditingController(text: b.title);
    final title = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Rename bookmark'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          enableIMEPersonalizedLearning: false,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, ctl.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    ctl.dispose();
    if (title == null) return;
    widget.store?.renameBookmark(b.id, title);
    _reload();
  }

  Future<void> _export() async {
    final html = widget.store?.exportBookmarksHtml();
    if (html == null) return;
    try {
      if (await saveTextFile(
        'bacchus-bookmarks.html',
        html,
        mime: 'text/html',
      )) {
        if (mounted) _snack(context, 'Bookmarks exported');
      }
    } on PlatformException catch (e) {
      if (mounted) _snack(context, 'Could not export: ${e.message}');
    }
  }

  Future<void> _import() async {
    try {
      final html = await openTextFile(mime: 'text/html');
      if (html == null) return;
      final n = widget.store?.importBookmarksHtml(html) ?? 0;
      _reload();
      if (mounted) _snack(context, 'Imported $n bookmark${n == 1 ? '' : 's'}');
    } on Object catch (e) {
      if (mounted) _snack(context, 'Could not import: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Bookmarks'),
        actions: [
          if (store != null)
            PopupMenuButton<String>(
              onSelected: (v) => v == 'import' ? _import() : _export(),
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'import',
                  child: Text('Import from HTML file'),
                ),
                PopupMenuItem(
                  value: 'export',
                  child: Text('Export as HTML file'),
                ),
              ],
            ),
        ],
      ),
      body: store == null
          ? const _Unavailable()
          : _items.isEmpty
          ? const Center(
              child: Text(
                'No bookmarks yet. Use the menu on a page to add one.',
              ),
            )
          : ListView.builder(
              itemCount: _items.length,
              itemBuilder: (context, i) {
                final b = _items[i];
                return ListTile(
                  leading: Icon(
                    b.query != null ? Icons.search : Icons.bookmark_outline,
                  ),
                  title: Text(
                    b.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    b.query != null ? 'Saved search' : b.url,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () {
                    Navigator.pop(context);
                    widget.onOpen(b.url, b.query);
                  },
                  trailing: PopupMenuButton<String>(
                    onSelected: (v) {
                      if (v == 'rename') {
                        _rename(b);
                      } else {
                        store.removeBookmark(b.id);
                        _reload();
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'rename', child: Text('Rename')),
                      PopupMenuItem(value: 'remove', child: Text('Remove')),
                    ],
                  ),
                );
              },
            ),
    );
  }
}
