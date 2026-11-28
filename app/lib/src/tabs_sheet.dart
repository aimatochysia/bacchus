// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:material_ui/material_ui.dart';

import 'browser_controller.dart';
import 'tab_session.dart';
import 'url_input.dart';

/// Tab switcher: normal and private tabs in separate sections. Each private
/// tab has its own cookie jar, so the sheet says so.
class TabsSheet extends StatelessWidget {
  const TabsSheet({
    super.key,
    required this.browser,
    required this.onNewTab,
    this.session,
  });
  final BrowserController browser;
  final void Function({required bool private}) onNewTab;

  /// Recently closed tabs (normal tabs only).
  final TabSession? session;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([browser, ?session]),
      builder: (context, _) {
        final normal = browser.tabs.where((t) => !t.private).toList();
        final private = browser.tabs.where((t) => t.private).toList();
        final scheme = Theme.of(context).colorScheme;
        final closed = session?.closed ?? const [];
        Widget tile(TabState t) {
          final selected = browser.active?.id == t.id;
          return ListTile(
            selected: selected,
            leading: Icon(
              t.private ? Icons.visibility_off_outlined : Icons.tab_outlined,
            ),
            title: Text(
              t.query != null ? 'Search: ${t.query}' : t.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              Uri.tryParse(displayUrl(t.url))?.host ?? '',
              maxLines: 1,
            ),
            trailing: IconButton(
              tooltip: 'Close tab',
              icon: const Icon(Icons.close),
              onPressed: () => browser.closeTab(t.id),
            ),
            onTap: () {
              browser.selectTab(t.id);
              Navigator.pop(context);
            },
          );
        }

        Widget header(
          String title,
          String hint, {
          required bool private,
          VoidCallback? closeAll,
        }) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 4, 0),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: Theme.of(context).textTheme.titleSmall),
                    Text(
                      hint,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              if (closeAll != null)
                TextButton(onPressed: closeAll, child: const Text('Close all')),
              IconButton(
                tooltip: private ? 'New private tab' : 'New tab',
                icon: const Icon(Icons.add),
                onPressed: () {
                  Navigator.pop(context);
                  onNewTab(private: private);
                },
              ),
            ],
          ),
        );

        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.8,
            ),
            child: ListView(
              shrinkWrap: true,
              children: [
                header('Tabs', '${normal.length} open', private: false),
                ...normal.map(tile),
                const Divider(),
                header(
                  'Private tabs',
                  'Each one is isolated and forgotten when closed.',
                  private: true,
                  closeAll: private.isEmpty
                      ? null
                      : () async {
                          for (final t in private) {
                            await browser.closeTab(t.id);
                          }
                        },
                ),
                ...private.map(tile),
                if (closed.isNotEmpty) ...[
                  const Divider(),
                  ExpansionTile(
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
                  ),
                ],
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      },
    );
  }
}
