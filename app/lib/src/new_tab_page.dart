// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'app_settings.dart';
import 'core/store.dart';

/// Trackers blocked today, for the new tab page. Only a number is kept
/// (never what was blocked or where), saved a few seconds after it changes.
class BlockedToday extends ChangeNotifier {
  BlockedToday(this._settings, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now {
    final parts = _settings.blockedToday.split(' ');
    if (parts.length == 2 && parts[0] == _today()) {
      _day = parts[0];
      _count = int.tryParse(parts[1]) ?? 0;
    }
  }

  final AppSettings _settings;
  final DateTime Function() _clock;
  int _count = 0;
  String _day = '';
  Timer? _timer;

  String _today() {
    final d = _clock();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }

  int get count {
    if (_day.isNotEmpty && _day != _today()) {
      _day = _today();
      _count = 0;
    }
    return _count;
  }

  void add(int n) {
    final today = _today();
    if (_day != today) {
      if (_day.isNotEmpty) _count = 0;
      _day = today;
    }
    _count += n;
    notifyListeners();
    _timer ??= Timer(const Duration(seconds: 10), flush);
  }

  void flush() {
    _timer?.cancel();
    _timer = null;
    if (_day.isEmpty) return;
    final v = '$_day $_count';
    if (_settings.blockedToday != v) _settings.blockedToday = v;
  }

  /// Burn: start again from 0.
  void clear() {
    _timer?.cancel();
    _timer = null;
    _count = 0;
    _day = '';
    _settings.blockedToday = '';
    notifyListeners();
  }

  @override
  void dispose() {
    flush();
    super.dispose();
  }
}

/// What new tabs show before anything is loaded: a search box (it focuses
/// the address bar), the most visited sites as tiles (pinned ones first),
/// and today's blocked-tracker count.
class NewTabPage extends StatefulWidget {
  const NewTabPage({
    super.key,
    required this.store,
    required this.private,
    required this.blocked,
    required this.searchHint,
    required this.onSearch,
    required this.onOpen,
    this.backgroundPath,
    this.backgroundVersion = 0,
    this.dim = 30,
  });

  /// A picture behind the page (app storage), or null for none.
  final String? backgroundPath;

  /// Changes when the picture file is replaced, so the old one is dropped.
  final int backgroundVersion;

  /// Darkening over the picture, 0 to 80 (%).
  final int dim;

  final Store? store;
  final bool private;
  final BlockedToday blocked;
  final String searchHint;
  final VoidCallback onSearch;
  final ValueChanged<String> onOpen;

  static const tileCount = 8;

  @override
  State<NewTabPage> createState() => _NewTabPageState();
}

class _NewTabPageState extends State<NewTabPage> {
  List<Tile> _tiles = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    try {
      _tiles = widget.store?.topSites(limit: NewTabPage.tileCount) ?? const [];
    } on Object {
      _tiles = const [];
    }
  }

  void _change(void Function(Store s) f) {
    final s = widget.store;
    if (s == null) return;
    try {
      f(s);
    } on Object {
      // Leave the tiles as they were.
    }
    setState(_load);
  }

  int get _pinnedCount => _tiles.where((t) => t.pinned).length;

  Future<void> _tileMenu(Tile t, int index) async {
    final pinned = t.pinned;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                t.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                t.url,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            ListTile(
              leading: Icon(pinned ? Icons.push_pin : Icons.push_pin_outlined),
              title: Text(pinned ? 'Unpin' : 'Pin'),
              onTap: () => Navigator.pop(c, pinned ? 'unpin' : 'pin'),
            ),
            if (pinned && index > 0)
              ListTile(
                leading: const Icon(Icons.arrow_back),
                title: const Text('Move left'),
                onTap: () => Navigator.pop(c, 'left'),
              ),
            if (pinned && index < _pinnedCount - 1)
              ListTile(
                leading: const Icon(Icons.arrow_forward),
                title: const Text('Move right'),
                onTap: () => Navigator.pop(c, 'right'),
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Remove'),
              subtitle: const Text("Won't come back as a most visited site"),
              onTap: () => Navigator.pop(c, 'remove'),
            ),
            ListTile(
              leading: const Icon(Icons.restore),
              title: const Text('Bring back removed sites'),
              onTap: () => Navigator.pop(c, 'restore'),
            ),
          ],
        ),
      ),
    );
    switch (choice) {
      case 'pin':
        _change((s) => s.pinTile(t.url, t.title));
      case 'unpin':
        _change((s) => s.unpinTile(t.url));
      case 'left':
        _change((s) => s.pinTile(t.url, t.title, index: index - 1));
      case 'right':
        _change((s) => s.pinTile(t.url, t.title, index: index + 1));
      case 'remove':
        _change((s) => s.removeTile(t.url));
      case 'restore':
        _change((s) => s.restoreTiles());
    }
  }

  Future<void> _pinBookmark() async {
    final store = widget.store;
    if (store == null) return;
    List<Bookmark> marks;
    try {
      marks = store
          .bookmarks()
          .where((b) => b.query == null && b.url.startsWith('http'))
          .toList();
    } on Object {
      marks = const [];
    }
    final picked = await showModalBottomSheet<Bookmark>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(c).height * 0.7,
          ),
          child: marks.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'No bookmarks yet. Bookmark a page with the star in the menu, '
                    'then pin it here.',
                  ),
                )
              : ListView(
                  shrinkWrap: true,
                  children: [
                    const ListTile(title: Text('Pin a bookmark')),
                    for (final b in marks)
                      ListTile(
                        leading: const Icon(Icons.bookmark_outline),
                        title: Text(
                          b.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          Uri.tryParse(b.url)?.host ?? b.url,
                          maxLines: 1,
                        ),
                        onTap: () => Navigator.pop(c, b),
                      ),
                  ],
                ),
        ),
      ),
    );
    if (picked != null) {
      _change((s) => s.pinTile(picked.url, picked.label, index: _pinnedCount));
    }
  }

  @override
  void didUpdateWidget(NewTabPage old) {
    super.didUpdateWidget(old);
    final path = old.backgroundPath;
    if (path != null && old.backgroundVersion != widget.backgroundVersion) {
      FileImage(File(path)).evict();
    }
  }

  @override
  Widget build(BuildContext context) {
    final path = widget.backgroundPath;
    if (path == null) {
      return _page(context, Theme.of(context).colorScheme.surface);
    }
    // On a picture: dimmed, with the page in its dark colours so text
    // stays readable.
    final look = ThemeData(
      colorSchemeSeed: Theme.of(context).colorScheme.primary,
      brightness: Brightness.dark,
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: Colors.black),
        Image.file(
          File(path),
          key: ValueKey('$path#${widget.backgroundVersion}'),
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
        ColoredBox(
          color: Colors.black.withValues(alpha: widget.dim.clamp(0, 80) / 100),
        ),
        Theme(
          data: look,
          child: Builder(builder: (c) => _page(c, Colors.transparent)),
        ),
      ],
    );
  }

  Widget _page(BuildContext context, Color background) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ColoredBox(
      color: background,
      child: LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth > 600;
          final perRow = wide ? 8 : 4;
          final tileWidth = ((box.maxWidth.clamp(0, 720) - 32) / perRow)
              .floorToDouble();
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 32, 16, 24),
            children: [
              Center(
                child: Icon(
                  widget.private ? Icons.masks_outlined : Icons.shield_outlined,
                  size: 40,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(height: 8),
              Center(
                child: Text(
                  widget.private ? 'Private tab' : 'Bacchus',
                  style: text.headlineSmall,
                ),
              ),
              if (widget.private)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Its own cookie jar. Nothing is kept when it closes.',
                    textAlign: TextAlign.center,
                    style: text.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              const SizedBox(height: 20),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Material(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(28),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(28),
                      onTap: widget.onSearch,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 14,
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.search, color: scheme.onSurfaceVariant),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                widget.searchHint,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodyLarge?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 24),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    children: [
                      for (var i = 0; i < _tiles.length; i++)
                        _TileView(
                          tile: _tiles[i],
                          width: tileWidth,
                          onTap: () => widget.onOpen(_tiles[i].url),
                          onMenu: () => _tileMenu(_tiles[i], i),
                        ),
                      if (widget.store != null &&
                          _tiles.length < NewTabPage.tileCount)
                        _AddTile(width: tileWidth, onTap: _pinBookmark),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 24),
              ListenableBuilder(
                listenable: widget.blocked,
                builder: (context, _) {
                  final n = widget.blocked.count;
                  return Text(
                    n == 0
                        ? 'No trackers blocked yet today.'
                        : 'Bacchus blocked $n tracker${n == 1 ? '' : 's'} and ads today.',
                    textAlign: TextAlign.center,
                    style: text.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  );
                },
              ),
            ],
          );
        },
      ),
    );
  }
}

class _TileView extends StatelessWidget {
  const _TileView({
    required this.tile,
    required this.width,
    required this.onTap,
    required this.onMenu,
  });
  final Tile tile;
  final double width;
  final VoidCallback onTap;
  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final host = Uri.tryParse(tile.url)?.host ?? '';
    final name = host.startsWith('www.') ? host.substring(4) : host;
    final letter = name.isEmpty ? '?' : name[0].toUpperCase();
    return SizedBox(
      width: width,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        onLongPress: onMenu,
        onSecondaryTap: onMenu,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          child: Column(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  CircleAvatar(
                    radius: 26,
                    backgroundColor: scheme.secondaryContainer,
                    child: Text(
                      letter,
                      style: TextStyle(
                        fontSize: 22,
                        color: scheme.onSecondaryContainer,
                      ),
                    ),
                  ),
                  if (tile.pinned)
                    Positioned(
                      right: -4,
                      top: -4,
                      child: Icon(
                        Icons.push_pin,
                        size: 16,
                        color: scheme.primary,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                tile.title.isNotEmpty ? tile.title : name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AddTile extends StatelessWidget {
  const _AddTile({required this.width, required this.onTap});
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: width,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          child: Column(
            children: [
              CircleAvatar(
                radius: 26,
                backgroundColor: scheme.surfaceContainerHighest,
                child: Icon(Icons.add, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 6),
              Text(
                'Pin a bookmark',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
