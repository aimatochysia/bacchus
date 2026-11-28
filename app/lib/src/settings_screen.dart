// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:material_ui/material_ui.dart';

import 'app_settings.dart';
import 'popup_policy.dart';
import 'search.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.settings, required this.popups});
  final AppSettings settings;
  final PopupPolicy popups;

  static String _days(int d) => switch (d) {
    0 => 'Forever',
    1 => '1 day',
    365 => '1 year',
    _ => '$d days',
  };

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final s = settings;
        final header = Theme.of(context).textTheme.titleSmall!
            .copyWith(color: Theme.of(context).colorScheme.primary);
        Widget section(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
          child: Text(t, style: header),
        );
        return Scaffold(
          appBar: AppBar(title: const Text('Settings')),
          body: ListView(
            children: [
              if (!s.persistent)
                const ListTile(
                  leading: Icon(Icons.warning_amber),
                  title: Text('Settings are not being saved'),
                  subtitle: Text('The encrypted store could not be opened.'),
                ),
              section('Search'),
              ListTile(
                leading: const Icon(Icons.search),
                title: const Text('Search engine'),
                subtitle: Text(s.searchEngine.label),
                onTap: () async {
                  final e = await showDialog<SearchEngine>(
                    context: context,
                    builder: (c) => SimpleDialog(
                      title: const Text('Search engine'),
                      children: [
                        for (final e in SearchEngine.values)
                          SimpleDialogOption(
                            onPressed: () => Navigator.pop(c, e),
                            child: Row(
                              children: [
                                Icon(
                                  e == s.searchEngine
                                      ? Icons.radio_button_checked
                                      : Icons.radio_button_off,
                                  size: 20,
                                ),
                                const SizedBox(width: 12),
                                Text(e.label),
                              ],
                            ),
                          ),
                      ],
                    ),
                  );
                  if (e != null) s.searchEngine = e;
                },
              ),
              if (s.searchEngine == SearchEngine.startpage)
                SwitchListTile(
                  secondary: const Icon(Icons.lock_outline),
                  title: const Text('Keep searches out of URLs'),
                  subtitle: const Text(
                    'Sends Startpage searches as a form (POST), so the terms '
                    'never show up in addresses, Referer headers or tab history.',
                  ),
                  value: s.startpagePost,
                  onChanged: (v) => s.startpagePost = v,
                ),
              section('History'),
              SwitchListTile(
                secondary: const Icon(Icons.history),
                title: const Text('Save history'),
                subtitle: const Text('Encrypted on this device. Private tabs are never saved.'),
                value: s.saveHistory,
                onChanged: (v) => s.saveHistory = v,
              ),
              SwitchListTile(
                secondary: const Icon(Icons.manage_search),
                title: const Text('Save search terms'),
                subtitle: const Text('Lets history show what you searched for.'),
                value: s.saveQueries,
                onChanged: s.saveHistory ? (v) => s.saveQueries = v : null,
              ),
              ListTile(
                leading: const Icon(Icons.timelapse),
                title: const Text('Keep history for'),
                subtitle: Text(_days(s.historyDays)),
                enabled: s.saveHistory,
                onTap: () async {
                  final d = await showDialog<int>(
                    context: context,
                    builder: (c) => SimpleDialog(
                      title: const Text('Keep history for'),
                      children: [
                        for (final d in AppSettings.historyChoices)
                          SimpleDialogOption(
                            onPressed: () => Navigator.pop(c, d),
                            child: Text(_days(d)),
                          ),
                      ],
                    ),
                  );
                  if (d != null) s.historyDays = d;
                },
              ),
              section('Popups'),
              ListTile(
                leading: const Icon(Icons.web_asset_off_outlined),
                title: const Text('Sites with a popup rule'),
                subtitle: Text('${popups.rules.length} remembered'),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(builder: (_) => _PopupSites(popups: popups)),
                ),
              ),
              section('About'),
              const ListTile(
                leading: Icon(Icons.info_outline),
                title: Text('Bacchus'),
                subtitle: Text(
                  'A private browser built on GeckoView. No telemetry, no accounts, '
                  'nothing leaves the device unless you open it. MPL-2.0.',
                ),
              ),
              ListTile(
                leading: const Icon(Icons.description_outlined),
                title: const Text('Open-source licenses'),
                onTap: () => showLicensePage(context: context, applicationName: 'Bacchus'),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _PopupSites extends StatefulWidget {
  const _PopupSites({required this.popups});
  final PopupPolicy popups;
  @override
  State<_PopupSites> createState() => _PopupSitesState();
}

class _PopupSitesState extends State<_PopupSites> {
  @override
  Widget build(BuildContext context) {
    final rules = widget.popups.rules.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    return Scaffold(
      appBar: AppBar(title: const Text('Popup rules')),
      body: rules.isEmpty
          ? const Center(child: Text('No site is trusted or blocked yet.'))
          : ListView(
              children: [
                for (final r in rules)
                  ListTile(
                    leading: Icon(
                      r.value == SitePopupRule.allow ? Icons.check_circle_outline : Icons.block,
                    ),
                    title: Text(Uri.tryParse(r.key)?.host ?? r.key),
                    subtitle: Text(
                      r.value == SitePopupRule.allow
                          ? 'Trusted: popups open'
                          : 'Blocked: popups never open',
                    ),
                    trailing: IconButton(
                      tooltip: 'Forget',
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(() => widget.popups.forget(r.key)),
                    ),
                  ),
              ],
            ),
    );
  }
}
