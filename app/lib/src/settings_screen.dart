// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'app_lock.dart';
import 'app_settings.dart';
import 'look.dart';
import 'look_settings.dart';
import 'lock_screen.dart';
import 'popup_policy.dart';
import 'safety.dart';
import 'search.dart';
import 'shortcuts.dart';
import 'site_prefs.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.settings,
    required this.popups,
    required this.safety,
    required this.onUpdateLists,
    this.lock,
    this.onDarkChanged,
    this.onKeyboardChanged,
    this.onSelfTest,
    this.onBlockingEngine,
    this.onBurnOnExitChanged,
    this.sitePrefs,
    this.canDrawOverlays,
    this.askOverlay,
    this.onTranslation,
    this.backgrounds,
  });

  /// The new tab page pictures (Appearance).
  final Backgrounds? backgrounds;

  /// "Display over other apps" is allowed (floating button Everywhere).
  final Future<bool> Function()? canDrawOverlays;

  /// Opens Android's screen to allow it.
  final Future<bool> Function()? askOverlay;

  /// Opens Settings → Translation (languages and sites).
  final VoidCallback? onTranslation;

  /// Zoom levels and desktop choices kept per site.
  final SitePrefs? sitePrefs;

  /// Called after "Burn when leaving Bacchus" was switched.
  final VoidCallback? onBurnOnExitChanged;

  /// Switches the blocking engine; returns an error message on failure.
  final Future<String?> Function(String engine)? onBlockingEngine;

  /// Runs the privacy self-test (results and debug log open in a sheet).
  final VoidCallback? onSelfTest;

  final VoidCallback? onKeyboardChanged;

  /// Called after a dark mode setting changed, to update open pages.
  final VoidCallback? onDarkChanged;
  final AppLock? lock;
  final AppSettings settings;
  final PopupPolicy popups;
  final Safety safety;
  final Future<void> Function() onUpdateLists;

  /// "Everywhere" needs Android's "Display over other apps". Asked only
  /// now; without it the button stays in Bacchus.
  Future<void> _chooseEverywhere(BuildContext context) async {
    final can = canDrawOverlays;
    final ask = askOverlay;
    if (can == null || ask == null) return;
    bool allowed;
    try {
      allowed = await can();
    } on Object {
      allowed = false;
    }
    if (allowed) {
      settings.audioFloating = 'everywhere';
      return;
    }
    if (!context.mounted) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Show the button over other apps?'),
        content: const Text(
          'Android asks you to allow "Display over other apps" for Bacchus. '
          'It is used only for the mixer button, only while a tab plays. '
          'You can take it back in Android settings at any time.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Open Android settings'),
          ),
        ],
      ),
    );
    if (go != true) return;
    final back = Completer<void>();
    final listener = AppLifecycleListener(
      onResume: () {
        if (!back.isCompleted) back.complete();
      },
    );
    try {
      if (!await ask()) return;
      await back.future.timeout(const Duration(minutes: 5));
      allowed = await can();
    } on Object {
      allowed = false;
    } finally {
      listener.dispose();
    }
    if (allowed) {
      settings.audioFloating = 'everywhere';
    } else {
      settings.audioFloating = 'app';
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Not allowed, so the button stays in Bacchus'),
          ),
        );
      }
    }
  }

  Future<void> _pickEngine(BuildContext context) async {
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Blocking engine'),
        children: [
          for (final (id, name, help) in const [
            (
              'shields',
              'Bacchus Shields',
              'Built in. Uses uBlock Origin\'s filter lists and scriptlets, '
                  'with per-site switches in the Shields panel.',
            ),
            (
              'ubo',
              'uBlock Origin',
              'The full extension, bundled with this app version. '
                  'Use its dashboard for lists and per-site settings.',
            ),
          ])
            ListTile(
              leading: Icon(
                settings.blockingEngine == id
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
              ),
              title: Text(name),
              subtitle: Text(help),
              onTap: () => Navigator.pop(context, id),
            ),
        ],
      ),
    );
    if (picked == null || picked == settings.blockingEngine) return;
    final error = await onBlockingEngine!(picked);
    if (error != null && context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Could not switch: $error')));
    }
  }

  static String _secs(int x) => switch (x) {
    0 => 'Immediately',
    < 3600 => '${x ~/ 60} min',
    _ => '${x ~/ 3600} h',
  };

  static String _days(int d) => switch (d) {
    0 => 'Forever',
    1 => '1 day',
    365 => '1 year',
    _ => '$d days',
  };

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([settings, safety]),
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
              ListTile(
                leading: const Icon(Icons.format_list_numbered),
                title: const Text('Number of suggestions'),
                subtitle: const Text(
                  'From your bookmarks and history, ranked on the phone by how '
                  'often and how recently you opened a page. Nothing is sent '
                  'to a search engine as you type.',
                ),
                trailing: DropdownButton<int>(
                  value: s.suggestionCount,
                  items: [
                    for (var i = 1; i <= 5; i++)
                      DropdownMenuItem(value: i, child: Text('$i')),
                  ],
                  onChanged: (v) {
                    if (v != null) s.suggestionCount = v;
                  },
                ),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.keyboard_tab),
                title: const Text('Complete addresses as you type'),
                subtitle: const Text(
                  'Typing "y" fills in a site you often open, like youtube.com. '
                  'Enter goes there; keep typing or delete to ignore it.',
                ),
                value: s.inlineComplete,
                onChanged: (v) => s.inlineComplete = v,
              ),
              section('Tabs'),
              ListTile(
                leading: const Icon(Icons.grid_view_outlined),
                title: const Text('Tab view'),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Cards show a small picture of each page, kept in memory '
                      'only and never saved.',
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<String>(
                      showSelectedIcon: false,
                      segments: [
                        for (final MapEntry(:key, :value)
                            in AppSettings.tabViews.entries)
                          ButtonSegment(value: key, label: Text(value)),
                      ],
                      selected: {s.tabView},
                      onSelectionChanged: (v) => s.tabView = v.first,
                    ),
                  ],
                ),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.dashboard_outlined),
                title: const Text('New tabs open on the Bacchus page'),
                subtitle: Text(
                  'Your most visited sites, pinned bookmarks and today\'s '
                  'blocked-tracker count. Off: ${s.searchEngine.label}\'s home page.',
                ),
                value: s.newTabPage,
                onChanged: (v) => s.newTabPage = v,
              ),
              SwitchListTile(
                secondary: const Icon(Icons.restore),
                title: const Text('Restore tabs when Bacchus opens'),
                subtitle: const Text(
                  'Normal tabs come back with their back and forward history. '
                  'Private tabs never do.',
                ),
                value: s.restoreTabs,
                onChanged: s.burnOnExit ? null : (v) => s.restoreTabs = v,
              ),
              SwitchListTile(
                secondary: const Icon(Icons.history_toggle_off),
                title: const Text('Keep recently closed tabs after restart'),
                subtitle: const Text(
                  'The last 25 closed normal tabs, in the tabs screen and with Ctrl+Shift+T. '
                  'Off: the list is forgotten when Bacchus closes.',
                ),
                value: s.keepClosedTabs,
                onChanged: s.burnOnExit ? null : (v) => s.keepClosedTabs = v,
              ),
              SwitchListTile(
                secondary: const Icon(Icons.local_fire_department_outlined),
                title: const Text('Burn when leaving Bacchus'),
                subtitle: const Text(
                  'Swiping Bacchus away from recent apps deletes cookies, site data and cache at once. '
                  'History, tabs, site settings and downloads go when Bacchus next opens, '
                  'so every start is a clean one. Bookmarks, passwords and settings stay.',
                ),
                value: s.burnOnExit,
                onChanged: (v) {
                  s.burnOnExit = v;
                  onBurnOnExitChanged?.call();
                },
              ),
              section('Gestures and keys'),
              ListTile(
                leading: const Icon(Icons.swipe_down_outlined),
                title: const Text('Pull down to reload'),
                subtitle: const Text(
                  'How far to pull at the top of a page. Pages that use the '
                  'gesture themselves, like maps, keep it.',
                ),
                trailing: DropdownButton<int>(
                  value: s.pullDistance,
                  items: [
                    for (final MapEntry(:key, :value)
                        in AppSettings.pullDistances.entries)
                      DropdownMenuItem(value: key, child: Text(value)),
                  ],
                  onChanged: (v) {
                    if (v != null) s.pullDistance = v;
                  },
                ),
              ),
              ListTile(
                leading: const Icon(Icons.keyboard_outlined),
                title: const Text('Keyboard shortcuts'),
                subtitle: const Text('Ctrl+T, Ctrl+W, Ctrl+F and more'),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const ShortcutsScreen(),
                  ),
                ),
              ),
              section('History'),
              SwitchListTile(
                secondary: const Icon(Icons.history),
                title: const Text('Save history'),
                subtitle: const Text(
                  'Encrypted on this device. Private tabs are never saved.',
                ),
                value: s.saveHistory,
                onChanged: (v) => s.saveHistory = v,
              ),
              SwitchListTile(
                secondary: const Icon(Icons.manage_search),
                title: const Text('Save search terms'),
                subtitle: const Text(
                  'Lets history show what you searched for.',
                ),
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
              section('Appearance'),
              LookSettings(settings: s, backgrounds: backgrounds),
              SwitchListTile(
                secondary: const Icon(Icons.dark_mode_outlined),
                title: const Text('Dark mode for sites'),
                subtitle: const Text(
                  'Built-in Dark Reader. Change it per site from the shield.',
                ),
                value: s.darkPages,
                onChanged: (v) {
                  s.darkPages = v;
                  onDarkChanged?.call();
                },
              ),
              for (final (label, get, set, min, max) in [
                (
                  'Brightness',
                  () => s.darkBrightness,
                  (int v) => s.darkBrightness = v,
                  50,
                  150,
                ),
                (
                  'Contrast',
                  () => s.darkContrast,
                  (int v) => s.darkContrast = v,
                  50,
                  150,
                ),
                (
                  'Sepia',
                  () => s.darkSepia,
                  (int v) => s.darkSepia = v,
                  0,
                  100,
                ),
              ])
                ListTile(
                  contentPadding: const EdgeInsets.only(left: 72, right: 16),
                  title: Text('$label ${get()}%'),
                  subtitle: Slider(
                    value: get().toDouble().clamp(
                      min.toDouble(),
                      max.toDouble(),
                    ),
                    min: min.toDouble(),
                    max: max.toDouble(),
                    divisions: (max - min) ~/ 5,
                    onChanged: (v) => set(v.round()),
                    onChangeEnd: (_) => onDarkChanged?.call(),
                  ),
                ),
              SwitchListTile(
                secondary: const Icon(Icons.keyboard_outlined),
                title: const Text('Built-in keyboard'),
                subtitle: const Text(
                  'Type in pages and the address bar without the system keyboard, '
                  'so no keyboard app sees what you type. Off while a physical keyboard is connected.',
                ),
                value: s.builtInKeyboard,
                onChanged: (v) {
                  s.builtInKeyboard = v;
                  onKeyboardChanged?.call();
                },
              ),
              section('Security'),
              if (lock != null) ...[
                SwitchListTile(
                  secondary: const Icon(Icons.lock_outline),
                  title: const Text('App lock'),
                  subtitle: Text(
                    lock!.enabled
                        ? 'PIN${s.appLockFingerprint ? ' or fingerprint' : ''} to open Bacchus'
                        : 'Off',
                  ),
                  value: lock!.enabled,
                  onChanged: (v) {
                    if (v) {
                      s.appLock = true;
                      Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => SetPinScreen(lock: lock!),
                        ),
                      );
                    } else {
                      lock!.turnOff();
                    }
                  },
                ),
                if (lock!.enabled) ...[
                  ListTile(
                    leading: const Icon(Icons.pin_outlined),
                    title: const Text('Change PIN'),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => SetPinScreen(lock: lock!),
                      ),
                    ),
                  ),
                  SwitchListTile(
                    secondary: const Icon(Icons.fingerprint),
                    title: const Text('Unlock with fingerprint'),
                    value: s.appLockFingerprint,
                    onChanged: (v) => s.appLockFingerprint = v,
                  ),
                  ListTile(
                    leading: const Icon(Icons.timer_outlined),
                    title: const Text('Lock after leaving Bacchus'),
                    subtitle: Text(_secs(s.appLockAfter.inSeconds)),
                    onTap: () async {
                      final v = await showDialog<int>(
                        context: context,
                        builder: (c) => SimpleDialog(
                          title: const Text('Lock after'),
                          children: [
                            for (final x in AppSettings.appLockChoices)
                              SimpleDialogOption(
                                onPressed: () => Navigator.pop(c, x),
                                child: Text(_secs(x)),
                              ),
                          ],
                        ),
                      );
                      if (v != null) s.appLockAfter = Duration(seconds: v);
                    },
                  ),
                ],
              ],
              SwitchListTile(
                secondary: const Icon(Icons.password),
                title: const Text('Offer to save passwords'),
                subtitle: const Text(
                  'Saved in the encrypted vault. Never in private tabs.',
                ),
                value: s.offerSavePasswords,
                onChanged: (v) => s.offerSavePasswords = v,
              ),
              for (final site in s.neverSave)
                ListTile(
                  leading: const Icon(Icons.do_not_disturb_on_outlined),
                  title: Text(
                    'Never save on ${Uri.tryParse(site)?.host ?? site}',
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => s.removeNeverSave(site),
                  ),
                ),
              section('Shields'),
              ListTile(
                leading: const Icon(Icons.shield_outlined),
                title: const Text('Blocking engine'),
                subtitle: Text(
                  s.blockingEngine == 'ubo'
                      ? 'uBlock Origin (bundled). Bacchus Shields stands down; '
                            'tracking-parameter removal and beacon blocking stay on.'
                      : 'Bacchus Shields: uBlock Origin\'s lists and scriptlets, built in.',
                ),
                enabled: onBlockingEngine != null,
                onTap: () => _pickEngine(context),
              ),
              section('Safety'),
              SwitchListTile(
                secondary: const Icon(Icons.gpp_good_outlined),
                title: const Text('Update phishing and malware lists daily'),
                subtitle: const Text(
                  'Whole lists are downloaded (URLhaus via malware-filter, Phishing Army); '
                  'pages and files are checked on this device only.',
                ),
                value: s.updateLists,
                onChanged: (v) => s.updateLists = v,
              ),
              ListTile(
                leading: const Icon(Icons.update),
                title: Text(
                  safety.updating ? 'Updating lists…' : 'Update lists now',
                ),
                subtitle: Text(_listsSummary()),
                enabled: safety.available && !safety.updating,
                onTap: onUpdateLists,
              ),
              ListTile(
                leading: const Icon(Icons.fingerprint_outlined),
                title: const Text('Known malware files (MalwareBazaar)'),
                subtitle: Text(
                  s.abuseChKey.isEmpty
                      ? 'Off. Needs your own free abuse.ch Auth-Key. Tap to add it.'
                      : 'abuse.ch key saved. Downloads are checked against recent malware hashes. Tap to remove the key.',
                ),
                onTap: () async {
                  if (s.abuseChKey.isNotEmpty) {
                    s.abuseChKey = '';
                    return;
                  }
                  final key = await _askKey(
                    context,
                    title: 'abuse.ch Auth-Key',
                    help:
                        'Sign in at auth.abuse.ch (free) and copy your Auth-Key. '
                        'It is stored encrypted on this device and only sent to abuse.ch '
                        'when the hash list is downloaded.',
                  );
                  if (key == null || key.isEmpty) return;
                  s.abuseChKey = key;
                  onUpdateLists();
                },
              ),
              SwitchListTile(
                secondary: const Icon(Icons.travel_explore),
                title: const Text('Check downloads on VirusTotal'),
                subtitle: Text(
                  s.virusTotalKey.isEmpty
                      ? 'Sends only the file\'s SHA-256, never the file. Needs your own free API key.'
                      : 'Sends only the file\'s SHA-256, never the file. API key saved.',
                ),
                value: s.virusTotalSwitch,
                onChanged: (v) async {
                  if (v && s.virusTotalKey.isEmpty) {
                    final key = await _askKey(context);
                    if (key == null || key.isEmpty) return;
                    s.virusTotalKey = key;
                  }
                  s.virusTotalSwitch = v;
                },
              ),
              if (s.virusTotalKey.isNotEmpty)
                ListTile(
                  leading: const Icon(Icons.key_off_outlined),
                  title: const Text('Forget VirusTotal API key'),
                  onTap: () {
                    s.virusTotalKey = '';
                    s.virusTotalSwitch = false;
                  },
                ),
              section('Sites'),
              SwitchListTile(
                secondary: const Icon(Icons.desktop_windows_outlined),
                title: const Text('Always use desktop sites'),
                subtitle: const Text(
                  'Pages load with the desktop layout, which suits a tablet. '
                  'Menu → Desktop site still switches one site back.',
                ),
                value: s.alwaysDesktop,
                onChanged: (v) => s.alwaysDesktop = v,
              ),
              if (sitePrefs case final prefs?)
                ListTile(
                  leading: const Icon(Icons.zoom_in),
                  title: const Text('Zoom and desktop sites'),
                  subtitle: const Text(
                    'Kept per site for normal tabs. Burn and "Forget this site" clear them.',
                  ),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => SitePrefsScreen(prefs: prefs),
                    ),
                  ),
                ),
              section('Translation'),
              SwitchListTile(
                secondary: const Icon(Icons.translate),
                title: const Text('Offer to translate pages'),
                subtitle: const Text(
                  'A translate button shows on pages in other languages. '
                  'Pages are translated on this phone.',
                ),
                value: s.translateOffer,
                onChanged: (v) => s.translateOffer = v,
              ),
              if (onTranslation != null)
                ListTile(
                  leading: const Icon(Icons.language),
                  title: const Text('Languages and sites'),
                  subtitle: const Text(
                    'Downloaded languages, always or never translate',
                  ),
                  onTap: onTranslation,
                ),
              section('Audio'),
              ListTile(
                leading: const Icon(Icons.graphic_eq),
                title: const Text('Floating mixer button'),
                subtitle: Text(switch (s.audioFloating) {
                  'off' => 'Off: the mixer is in the menu (Sound)',
                  'everywhere' =>
                    'Over Bacchus and over other apps while a tab plays',
                  _ => 'Over Bacchus while a tab plays',
                }),
                trailing: DropdownButton<String>(
                  value: s.audioFloating,
                  items: [
                    for (final MapEntry(:key, :value)
                        in AppSettings.audioFloatingChoices.entries)
                      DropdownMenuItem(value: key, child: Text(value)),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    if (v == 'everywhere') {
                      _chooseEverywhere(context);
                    } else {
                      s.audioFloating = v;
                    }
                  },
                ),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.headphones_outlined),
                title: const Text('Keep playing in the background'),
                subtitle: const Text(
                  'Sound goes on when you leave Bacchus or turn the screen '
                  'off, with play and pause in a notification. Private tabs '
                  'show only "Private tab" there.',
                ),
                value: s.audioBackground,
                onChanged: (v) => s.audioBackground = v,
              ),
              SwitchListTile(
                secondary: const Icon(Icons.queue_music_outlined),
                title: const Text('Play in several tabs at once'),
                subtitle: const Text(
                  'Off: a tab that starts playing pauses the others.',
                ),
                value: s.audioMultiple,
                onChanged: (v) => s.audioMultiple = v,
              ),
              section('Popups'),
              ListTile(
                leading: const Icon(Icons.web_asset_off_outlined),
                title: const Text('Sites with a popup rule'),
                subtitle: Text('${popups.rules.length} remembered'),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => _PopupSites(popups: popups),
                  ),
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
              if (onSelfTest != null)
                ListTile(
                  leading: const Icon(Icons.science_outlined),
                  title: const Text('Run privacy self-test'),
                  subtitle: const Text(
                    'Checks that blocking, encryption and the other protections work. '
                    'The results and a debug log can be exported.',
                  ),
                  onTap: () {
                    Navigator.of(context).pop();
                    onSelfTest!();
                  },
                ),
              ListTile(
                leading: const Icon(Icons.description_outlined),
                title: const Text('Open-source licenses'),
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: 'Bacchus',
                  applicationLegalese: 'MPL-2.0. Built on Mozilla GeckoView.',
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

extension on SettingsScreen {
  String _listsSummary() {
    if (!safety.available) return 'Not available';
    final c = safety.counts;
    final t = settings.listsUpdated;
    final when = t == null
        ? 'never updated'
        : 'updated ${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
    final errs = safety.lastError.isEmpty
        ? ''
        : '\nLast error: ${safety.lastError.values.first}';
    return '${c['phishing_hosts'] ?? 0} phishing domains, '
        '${(c['malware_hosts'] ?? 0) + (c['malware_urls'] ?? 0)} malware domains and URLs, '
        '${c['malware_hashes'] ?? 0} malware hashes; $when$errs';
  }

  Future<String?> _askKey(
    BuildContext context, {
    String title = 'VirusTotal API key',
    String help =
        'Create a free account at virustotal.com and copy your API key from your '
        'profile. It is stored encrypted on this device.',
  }) async {
    final ctl = TextEditingController();
    final key = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(help),
            const SizedBox(height: 12),
            TextField(
              controller: ctl,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              decoration: const InputDecoration(labelText: 'API key'),
            ),
          ],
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
    return key;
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
    final rules = widget.popups.rules.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return Scaffold(
      appBar: AppBar(title: const Text('Popup rules')),
      body: rules.isEmpty
          ? const Center(child: Text('No site is trusted or blocked yet.'))
          : ListView(
              children: [
                for (final r in rules)
                  ListTile(
                    leading: Icon(
                      r.value == SitePopupRule.allow
                          ? Icons.check_circle_outline
                          : Icons.block,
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
                      onPressed: () =>
                          setState(() => widget.popups.forget(r.key)),
                    ),
                  ),
              ],
            ),
    );
  }
}

/// Settings → Zoom and desktop sites: what is kept per site, with a reset.
class SitePrefsScreen extends StatelessWidget {
  const SitePrefsScreen({super.key, required this.prefs});
  final SitePrefs prefs;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Zoom and desktop sites')),
      body: ListenableBuilder(
        listenable: prefs,
        builder: (context, _) {
          final all = prefs.saved();
          if (all.isEmpty) {
            return const Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'Nothing saved yet. Zoom (menu → Zoom, or Ctrl+plus) and '
                'menu → Desktop site are remembered here per site.',
                textAlign: TextAlign.center,
              ),
            );
          }
          return ListView(
            children: [
              for (final e in all)
                ListTile(
                  leading: const Icon(Icons.public),
                  title: Text(e.domain),
                  subtitle: Text(
                    [
                      if (e.zoom != null) 'Zoom ${e.zoom} %',
                      if (e.desktop != null)
                        e.desktop! ? 'Desktop site' : 'Mobile site',
                    ].join(' · '),
                  ),
                  trailing: IconButton(
                    tooltip: 'Reset ${e.domain}',
                    icon: const Icon(Icons.restart_alt),
                    onPressed: () => prefs.reset(e.domain),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
