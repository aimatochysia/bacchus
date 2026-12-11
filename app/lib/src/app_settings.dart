// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';

import 'core/store.dart';
import 'search.dart';

/// App settings, kept in the encrypted store (or only in memory when the
/// store isn't available, e.g. in widget tests).
class AppSettings extends ChangeNotifier {
  AppSettings([this._store]) {
    try {
      _values.addAll(_store?.settings() ?? const {});
    } on Object {
      // A broken store must not stop the browser from starting.
    }
  }

  final Store? _store;
  final Map<String, String> _values = {};

  /// Whether settings survive a restart (false without a store).
  bool get persistent => _store != null;

  String? _get(String key) => _values[key];

  void _set(String key, String? value) {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
    try {
      _store?.setSetting(key, value);
    } on Object {
      // Kept in memory for this session.
    }
    notifyListeners();
  }

  bool _bool(String key, bool def) => switch (_get(key)) {
    'true' => true,
    'false' => false,
    _ => def,
  };

  /// Normal tabs come back when Bacchus opens (private tabs never do).
  bool get restoreTabs => _bool('restore_tabs', true);
  set restoreTabs(bool v) => _set('restore_tabs', '$v');

  /// The recently closed tabs list survives a restart.
  bool get keepClosedTabs => _bool('keep_closed_tabs', true);
  set keepClosedTabs(bool v) => _set('keep_closed_tabs', '$v');

  /// Burn runs when Bacchus is swiped away from recent apps.
  bool get burnOnExit => _bool('burn_on_exit', false);
  set burnOnExit(bool v) => _set('burn_on_exit', '$v');

  /// Address-bar suggestions shown while typing (1 to 5).
  int get suggestionCount =>
      (int.tryParse(_get('suggestion_count') ?? '') ?? 3).clamp(1, 5);
  set suggestionCount(int v) => _set('suggestion_count', '${v.clamp(1, 5)}');

  /// The best match is filled in as you type ("y" → "youtube.com").
  bool get inlineComplete => _bool('inline_complete', true);
  set inlineComplete(bool v) => _set('inline_complete', '$v');

  /// New tabs open on the Bacchus page (tiles); off: the search engine's
  /// home page.
  bool get newTabPage => _bool('new_tab_page', true);
  set newTabPage(bool v) => _set('new_tab_page', '$v');

  /// Pages load as desktop sites unless a site was switched back
  /// (suits a tablet).
  bool get alwaysDesktop => _bool('always_desktop', false);
  set alwaysDesktop(bool v) => _set('always_desktop', '$v');

  /// Pull down to reload: how far to pull, in dp (0 = off).
  static const pullDistances = {
    0: 'Off',
    80: 'Short',
    120: 'Medium',
    180: 'Long',
  };
  int get pullDistance {
    final v = int.tryParse(_get('pull_distance') ?? '');
    return pullDistances.containsKey(v) ? v! : 120;
  }

  set pullDistance(int v) =>
      _set('pull_distance', '${pullDistances.containsKey(v) ? v : 120}');

  // ---- audio ----

  /// Floating mixer button: 'off' (mixer in the menu only), 'app' (over
  /// Bacchus while a tab plays) or 'everywhere' (over other apps too, needs
  /// Android's "Display over other apps").
  static const audioFloatingChoices = {
    'off': 'Off',
    'app': 'In Bacchus',
    'everywhere': 'Everywhere',
  };
  String get audioFloating {
    final v = _get('audio_floating');
    return audioFloatingChoices.containsKey(v) ? v! : 'app';
  }

  set audioFloating(String v) =>
      _set('audio_floating', audioFloatingChoices.containsKey(v) ? v : 'app');

  /// Sound keeps playing when Bacchus is in the background (with a media
  /// notification).
  bool get audioBackground => _bool('audio_background', true);
  set audioBackground(bool v) => _set('audio_background', '$v');

  /// Several tabs may play at once. Off: a tab that starts pauses the rest.
  bool get audioMultiple => _bool('audio_multiple', false);
  set audioMultiple(bool v) => _set('audio_multiple', '$v');

  /// Show the translate button on pages in other languages.
  bool get translateOffer => _bool('translate_offer', true);
  set translateOffer(bool v) => _set('translate_offer', '$v');

  // ---- look ----

  static const themeModes = {
    'system': 'Follow system',
    'light': 'Light',
    'dark': 'Dark',
  };

  /// Light, dark or the phone's setting, for Bacchus's own screens.
  String get themeMode => _choice('theme_mode', themeModes, 'system');
  set themeMode(String v) => _set('theme_mode', v);

  /// Accent colours to pick from (ARGB), with their names.
  static const accents = <int, String>{
    0xFF8E2BD6: 'Grape',
    0xFF5B1A8C: 'Deep purple',
    0xFF1A73E8: 'Blue',
    0xFF00897B: 'Teal',
    0xFF2E7D32: 'Green',
    0xFFF9A825: 'Amber',
    0xFFE8710A: 'Orange',
    0xFFC62828: 'Red',
    0xFFD81B60: 'Pink',
    0xFF546E7A: 'Slate',
  };
  static const defaultAccent = 0xFF8E2BD6;
  static const defaultPrivateAccent = 0xFF5B1A8C;

  int _accent(String key, int def) {
    final v = int.tryParse(_get(key) ?? '');
    return v != null && accents.containsKey(v) ? v : def;
  }

  /// Accent colour for normal tabs and Bacchus's screens.
  int get accent => _accent('accent', defaultAccent);
  set accent(int v) => _set('accent', '$v');

  /// Accent colour while a private tab is shown (always on a dark look).
  int get privateAccent => _accent('private_accent', defaultPrivateAccent);
  set privateAccent(int v) => _set('private_accent', '$v');

  static const tabViews = {'list': 'List', 'cards': 'Cards'};

  /// The tabs screen as a list, or as cards with page previews.
  String get tabView => _choice('tab_view', tabViews, 'list');
  set tabView(String v) => _set('tab_view', v);

  /// A picture from the gallery behind the new tab page, kept in app
  /// storage (not the encrypted store; Burn leaves it). Changing it bumps
  /// the version so the page reloads the file.
  bool get background => _bool('background', false);
  set background(bool v) => _set('background', '$v');
  int get backgroundVersion => int.tryParse(_get('background_v') ?? '') ?? 0;
  void backgroundChanged() => _set('background_v', '${backgroundVersion + 1}');

  /// How much the picture is dimmed so text stays readable, 0 to 80 (%).
  int get backgroundDim =>
      (int.tryParse(_get('background_dim') ?? '') ?? 30).clamp(0, 80);
  set backgroundDim(int v) => _set('background_dim', '${v.clamp(0, 80)}');

  static const privateBackgrounds = {
    'none': 'None',
    'same': 'Same as normal tabs',
    'own': 'Its own picture',
  };

  /// What private tabs show behind their new tab page.
  String get privateBackground =>
      _choice('private_background', privateBackgrounds, 'none');
  set privateBackground(String v) => _set('private_background', v);

  // ---- reader view ----

  static const readerFonts = {'sans': 'Sans serif', 'serif': 'Serif'};
  static const readerWidths = {
    'narrow': 'Narrow',
    'medium': 'Medium',
    'wide': 'Wide',
  };
  static const readerThemes = {
    'auto': 'Auto',
    'light': 'Light',
    'sepia': 'Sepia',
    'dark': 'Dark',
  };

  String get readerFont => _choice('reader_font', readerFonts, 'sans');
  set readerFont(String v) => _set('reader_font', v);

  /// Text size in reader view, in CSS pixels (14 to 28).
  int get readerSize =>
      (int.tryParse(_get('reader_size') ?? '') ?? 18).clamp(14, 28);
  set readerSize(int v) => _set('reader_size', '${v.clamp(14, 28)}');

  String get readerWidth => _choice('reader_width', readerWidths, 'medium');
  set readerWidth(String v) => _set('reader_width', v);

  /// Auto: dark when dark pages are on or the phone is in dark mode.
  String get readerTheme => _choice('reader_theme', readerThemes, 'auto');
  set readerTheme(String v) => _set('reader_theme', v);

  String _choice(String key, Map<String, String> choices, String def) {
    final v = _get(key);
    return v != null && choices.containsKey(v) ? v : def;
  }

  /// Android 13+ was asked for the notification permission (once).
  bool get notificationsAsked => _bool('notifications_asked', false);
  set notificationsAsked(bool v) => _set('notifications_asked', '$v');

  /// Trackers blocked today, as "YYYY-MM-DD count" (for the new tab page).
  String get blockedToday => _get('blocked_today') ?? '';
  set blockedToday(String v) => _set('blocked_today', v);

  /// First-run screens were shown (or skipped).
  bool get onboarded => _bool('onboarded', false);
  set onboarded(bool v) => _set('onboarded', '$v');

  SearchEngine get searchEngine => SearchEngine.byName(_get('search_engine'));
  set searchEngine(SearchEngine e) => _set('search_engine', e.name);

  /// Startpage searches are sent as POST so the query is in no URL.
  bool get startpagePost => _bool('startpage_post', true);
  set startpagePost(bool v) => _set('startpage_post', '$v');

  /// Record visited pages (normal tabs only; private tabs never are).
  bool get saveHistory => _bool('save_history', true);
  set saveHistory(bool v) => _set('save_history', '$v');

  /// Keep search terms with the history entry of a results page.
  bool get saveQueries => _bool('save_queries', true);
  set saveQueries(bool v) => _set('save_queries', '$v');

  /// Days of history to keep; 0 keeps everything.
  int get historyDays => int.tryParse(_get('history_days') ?? '') ?? 90;
  set historyDays(int v) => _set('history_days', '$v');

  static const historyChoices = [1, 7, 30, 90, 365, 0];

  /// Download the phishing/malware lists once a day.
  bool get updateLists => _bool('update_lists', true);
  set updateLists(bool v) => _set('update_lists', '$v');

  DateTime? get listsUpdated {
    final v = int.tryParse(_get('lists_updated') ?? '');
    return v == null ? null : DateTime.fromMillisecondsSinceEpoch(v * 1000);
  }

  set listsUpdated(DateTime? t) => _set(
    'lists_updated',
    t == null ? null : '${t.millisecondsSinceEpoch ~/ 1000}',
  );

  bool get listsDue {
    final t = listsUpdated;
    return updateLists &&
        (t == null || DateTime.now().difference(t) > const Duration(hours: 24));
  }

  /// Optional VirusTotal lookup of a download's hash (never the file). Off by
  /// default; needs the user's own API key.
  bool get virusTotal => _bool('virustotal', false) && virusTotalKey.isNotEmpty;
  bool get virusTotalSwitch => _bool('virustotal', false);
  set virusTotalSwitch(bool v) => _set('virustotal', '$v');
  String get virusTotalKey => _get('virustotal_key') ?? '';
  set virusTotalKey(String v) =>
      _set('virustotal_key', v.trim().isEmpty ? null : v.trim());

  /// The user's own abuse.ch Auth-Key, for the MalwareBazaar hash list.
  String get abuseChKey => _get('abusech_key') ?? '';
  set abuseChKey(String v) =>
      _set('abusech_key', v.trim().isEmpty ? null : v.trim());

  /// Which engine blocks ads and trackers: 'shields' (built in) or 'ubo'
  /// (the bundled uBlock Origin). Only one is active at a time.
  String get blockingEngine =>
      _get('blocking_engine') == 'ubo' ? 'ubo' : 'shields';
  set blockingEngine(String v) =>
      _set('blocking_engine', v == 'ubo' ? 'ubo' : null);

  /// Dark mode for web pages (Dark Reader), with its theme.
  bool get darkPages => _bool('dark_pages', false);
  set darkPages(bool v) => _set('dark_pages', '$v');
  int get darkBrightness => int.tryParse(_get('dark_brightness') ?? '') ?? 100;
  set darkBrightness(int v) => _set('dark_brightness', '$v');
  int get darkContrast => int.tryParse(_get('dark_contrast') ?? '') ?? 100;
  set darkContrast(int v) => _set('dark_contrast', '$v');
  int get darkSepia => int.tryParse(_get('dark_sepia') ?? '') ?? 0;
  set darkSepia(int v) => _set('dark_sepia', '$v');

  /// Use the built-in Rust keyboard when no physical keyboard is connected.
  bool get builtInKeyboard => _bool('builtin_keyboard', true);
  set builtInKeyboard(bool v) => _set('builtin_keyboard', '$v');

  /// App lock with PIN (and fingerprint), on by default.
  bool get appLock => _bool('app_lock', true);
  set appLock(bool v) => _set('app_lock', '$v');
  String get appPinHash => _get('app_pin') ?? '';
  set appPinHash(String v) => _set('app_pin', v.isEmpty ? null : v);

  /// Wrong PIN tries in a row and when the wait after them ends (ms since
  /// epoch), kept here so swiping the app away doesn't reset the wait.
  int get appPinFailures => int.tryParse(_get('app_pin_failures') ?? '') ?? 0;
  set appPinFailures(int v) => _set('app_pin_failures', v == 0 ? null : '$v');
  int get appPinBlockedUntil =>
      int.tryParse(_get('app_pin_blocked_until') ?? '') ?? 0;
  set appPinBlockedUntil(int v) =>
      _set('app_pin_blocked_until', v == 0 ? null : '$v');
  bool get appLockFingerprint => _bool('app_lock_fingerprint', true);
  set appLockFingerprint(bool v) => _set('app_lock_fingerprint', '$v');

  /// Lock again after being in the background this long.
  Duration get appLockAfter =>
      Duration(seconds: int.tryParse(_get('app_lock_after') ?? '') ?? 60);
  set appLockAfter(Duration d) => _set('app_lock_after', '${d.inSeconds}');
  static const appLockChoices = [0, 60, 300, 900, 3600];

  /// Vault locks after this long without use.
  Duration get vaultLockAfter =>
      Duration(seconds: int.tryParse(_get('vault_lock_after') ?? '') ?? 300);
  set vaultLockAfter(Duration d) => _set('vault_lock_after', '${d.inSeconds}');

  /// Offer to save passwords typed into login forms.
  bool get offerSavePasswords => _bool('offer_save_passwords', true);
  set offerSavePasswords(bool v) => _set('offer_save_passwords', '$v');

  /// Sites where saving was declined with "Never".
  Set<String> get neverSave =>
      (_get('never_save') ?? '').split('\n').where((e) => e.isNotEmpty).toSet();
  void addNeverSave(String site) =>
      _set('never_save', ({...neverSave, site}.toList()..sort()).join('\n'));
  void removeNeverSave(String site) =>
      _set('never_save', (neverSave..remove(site)).toList().join('\n'));

  String get homeUrl => searchEngine.home;

  /// URL to load for a search typed in the address bar.
  String searchFor(String query) =>
      searchUrl(searchEngine, query, startpagePost: startpagePost);
}
