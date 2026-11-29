// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:material_ui/material_ui.dart';

import 'browser_controller.dart';
import 'tab_session.dart';
import 'url_input.dart';

/// Columns of tab cards for a screen [width]: 2 on phones, 3 or 4 on
/// tablets.
int tabCardColumns(double width) => width >= 900
    ? 4
    : width >= 600
    ? 3
    : 2;

/// Tab switcher. Normal and private tabs are on separate pages (each
/// private tab has its own cookie jar, so that page says so), shown as a
/// list or as cards with page previews ([cards]).
class TabsSheet extends StatefulWidget {
  const TabsSheet({
    super.key,
    required this.browser,
    required this.onNewTab,
    this.session,
    this.cards = false,
    this.privateLook,
  });
  final BrowserController browser;
  final void Function({required bool private}) onNewTab;

  /// Recently closed tabs (normal tabs only).
  final TabSession? session;

  /// Cards with previews instead of a list.
  final bool cards;

  /// The private page's colours (the private accent, in the sheet's own
  /// brightness); null keeps the app's.
  final ThemeData? privateLook;

  @override
  State<TabsSheet> createState() => _TabsSheetState();
}

class _TabsSheetState extends State<TabsSheet> {
  // Opens on the page of the tab in front.
  late bool _private = widget.browser.active?.private ?? false;

  BrowserController get browser => widget.browser;

  void _open(TabState t) {
    browser.selectTab(t.id);
    Navigator.pop(context);
  }

  String _title(TabState t) => t.query != null ? 'Search: ${t.query}' : t.label;

  String _host(TabState t) => Uri.tryParse(displayUrl(t.url))?.host ?? '';

  Widget _tile(TabState t) {
    final selected = browser.active?.id == t.id;
    return ListTile(
      selected: selected,
      leading: Icon(t.private ? Icons.masks_outlined : Icons.tab_outlined),
      title: Text(_title(t), maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(_host(t), maxLines: 1),
      trailing: IconButton(
        tooltip: 'Close tab',
        icon: const Icon(Icons.close),
        onPressed: () => browser.closeTab(t.id),
      ),
      onTap: () => _open(t),
    );
  }

  Widget _card(TabState t) {
    final scheme = Theme.of(context).colorScheme;
    final selected = browser.active?.id == t.id;
    final shot = browser.preview(t.id);
    final host = _host(t);
    return Semantics(
      selected: selected,
      button: true,
      label: _title(t),
      child: Material(
        color: scheme.surfaceContainerHigh,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: selected ? scheme.primary : scheme.outlineVariant,
            width: selected ? 3 : 1,
          ),
        ),
        child: InkWell(
          onTap: () => _open(t),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 2, 0, 0),
                child: Row(
                  children: [
                    Icon(
                      t.private ? Icons.masks_outlined : Icons.public,
                      size: 16,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _title(t),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close tab',
                      visualDensity: VisualDensity.compact,
                      iconSize: 18,
                      icon: const Icon(Icons.close),
                      onPressed: () => browser.closeTab(t.id),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: shot != null
                    ? Image.memory(
                        shot,
                        fit: BoxFit.cover,
                        alignment: Alignment.topCenter,
                        gaplessPlayback: true,
                        // Previews are small already.
                        filterQuality: FilterQuality.medium,
                        errorBuilder: (_, _, _) => _placeholder(t, host),
                      )
                    : _placeholder(t, host),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// A card without a preview yet (not shown since it opened, or blank).
  Widget _placeholder(TabState t, String host) {
    final scheme = Theme.of(context).colorScheme;
    final letter = t.blank
        ? null
        : (host.replaceFirst(RegExp(r'^www\.'), '').characters.firstOrNull ??
                  '')
              .toUpperCase();
    return ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              radius: 22,
              backgroundColor: scheme.secondaryContainer,
              foregroundColor: scheme.onSecondaryContainer,
              child: letter == null || letter.isEmpty
                  ? const Icon(Icons.add)
                  : Text(letter, style: const TextStyle(fontSize: 20)),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                t.blank ? 'New tab' : host,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(int count) {
    final scheme = Theme.of(context).colorScheme;
    final tabs = browser.tabs.where((t) => t.private == _private).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 4, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _private
                  ? 'Each private tab is isolated and forgotten when closed.'
                  : '$count open',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          if (_private && tabs.isNotEmpty)
            TextButton(
              onPressed: () async {
                for (final t in tabs) {
                  await browser.closeTab(t.id);
                }
              },
              child: const Text('Close all'),
            ),
          IconButton(
            tooltip: _private ? 'New private tab' : 'New tab',
            icon: const Icon(Icons.add),
            onPressed: () {
              Navigator.pop(context);
              widget.onNewTab(private: _private);
            },
          ),
        ],
      ),
    );
  }

  Widget _closed() {
    final session = widget.session;
    final closed = session?.closed ?? const [];
    if (_private || closed.isEmpty) return const SizedBox.shrink();
    return ExpansionTile(
      leading: const Icon(Icons.history),
      title: const Text('Recently closed'),
      subtitle: Text(
        '${closed.length} tab${closed.length == 1 ? '' : 's'}. '
        'Reopen the last one with Ctrl+Shift+T.',
      ),
      children: [
        for (var i = 0; i < closed.length; i++)
          ListTile(
            dense: true,
            leading: const Icon(Icons.restore_page_outlined),
            title: Text(
              closed[i].label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              Uri.tryParse(closed[i].url)?.host ?? '',
              maxLines: 1,
            ),
            onTap: () {
              session!.reopen(i);
              Navigator.pop(context);
            },
          ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: session!.clearClosed,
            child: const Text('Clear list'),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([browser, ?widget.session]),
      builder: (context, _) {
        final normal = browser.tabs.where((t) => !t.private).toList();
        final private = browser.tabs.where((t) => t.private).toList();
        final shown = _private ? private : normal;
        final size = MediaQuery.sizeOf(context);
        final columns = tabCardColumns(size.width);
        final pages = Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: false,
                icon: const Icon(Icons.tab_outlined),
                label: Text('Tabs (${normal.length})'),
              ),
              ButtonSegment(
                value: true,
                icon: const Icon(Icons.masks_outlined),
                label: Text('Private (${private.length})'),
              ),
            ],
            selected: {_private},
            onSelectionChanged: (v) => setState(() => _private = v.first),
          ),
        );
        final body = widget.cards && shown.isNotEmpty
            ? GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 0.72,
                ),
                itemCount: shown.length,
                itemBuilder: (_, i) => _card(shown[i]),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (shown.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        _private ? 'No private tabs' : 'No tabs',
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ),
                  ...shown.map(_tile),
                ],
              );
        Widget page = SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: size.height * 0.85),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  pages,
                  _header(shown.length),
                  body,
                  _closed(),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          ),
        );
        final look = widget.privateLook;
        if (_private && look != null) page = Theme(data: look, child: page);
        return page;
      },
    );
  }
}
