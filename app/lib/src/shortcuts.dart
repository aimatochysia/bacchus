// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:material_ui/material_ui.dart';

/// Keyboard shortcuts, for a physical or Bluetooth keyboard. The keys are
/// read in MainActivity.shortcutFor (before the page sees them, so they also
/// work while a page has focus); this list is what Settings shows.
const keyboardShortcuts = <(String, List<(String, String)>)>[
  (
    'Tabs',
    [
      ('Ctrl+T', 'New tab'),
      ('Ctrl+Shift+N', 'New private tab'),
      ('Ctrl+W', 'Close tab'),
      ('Ctrl+Shift+T', 'Reopen closed tab'),
      ('Ctrl+Tab', 'Next tab'),
      ('Ctrl+Shift+Tab', 'Previous tab'),
      (
        'Ctrl+1 … Ctrl+8',
        'Go to tab 1 to 8 (normal or private, like the current one)',
      ),
      ('Ctrl+9', 'Go to the last tab'),
    ],
  ),
  (
    'Page',
    [
      ('Ctrl+R or F5', 'Reload'),
      ('Alt+Left', 'Back'),
      ('Alt+Right', 'Forward'),
      ('Ctrl+F', 'Find in page'),
      ('Ctrl+L', 'Address bar'),
      ('Ctrl+D', 'Bookmark this page'),
      ('Ctrl+plus / Ctrl+minus', 'Zoom in / out (kept for the site)'),
      ('Ctrl+0', 'Zoom back to 100 %'),
    ],
  ),
  (
    'Screens',
    [('Ctrl+H', 'History'), ('Ctrl+J', 'Downloads'), ('Ctrl+B', 'Bookmarks')],
  ),
];

/// Settings → Keyboard shortcuts.
class ShortcutsScreen extends StatelessWidget {
  const ShortcutsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Keyboard shortcuts')),
      body: ListView(
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              'With a keyboard plugged in or connected over Bluetooth. '
              'They work while a page has focus too.',
            ),
          ),
          for (final (group, keys) in keyboardShortcuts) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(
                group,
                style: theme.textTheme.titleSmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
            for (final (key, what) in keys)
              ListTile(
                dense: true,
                title: Text(what),
                trailing: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    key,
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
