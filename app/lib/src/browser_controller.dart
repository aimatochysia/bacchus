// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A popup or new-tab request the engine blocked and reported to us.
class PopupRequest {
  PopupRequest(this.tab, this.opener, this.target);
  final int tab;
  final String opener;
  final String target;
}

/// State of one tab, mirrored from the engine.
class TabState {
  TabState(this.id, {required this.private});
  final int id;
  final bool private;
  String url = '';
  String title = '';
  int progress = 0;
  bool loading = false;
  bool canGoBack = false;
  bool canGoForward = false;

  /// A page input has focus and wants the built-in keyboard.
  bool keyboard = false;

  /// Shown as a desktop site (desktop user agent and layout).
  bool desktop = false;

  /// Requests Shields blocked on the current page.
  int blocked = 0;

  // ---- sound (audio mixer) ----

  /// The page has a media session Gecko can control (it played sound).
  bool mediaActive = false;

  /// Sound is playing now.
  bool playing = false;

  /// What the page says is playing (often the page title).
  String mediaTitle = '';

  /// Mixer volume in percent and mute, for this tab only (never saved).
  int volume = 100;
  bool muted = false;

  // ---- reader view ----

  /// The page looks like an article, so reader view can show it.
  bool readerable = false;

  /// Reader view is showing.
  bool readerOn = false;

  /// Why the last try to show reader view failed, or ''.
  String readerError = '';

  // ---- translation (Firefox's translator in Gecko) ----

  /// Gecko thinks the page is in a language the user doesn't read.
  bool translateExpected = false;

  /// The page language Gecko detected, and the user's language.
  String translateDocLang = '';
  String translateUserLang = '';

  /// Gecko can translate from the page language.
  bool translateSupported = false;

  /// The translation asked for ('' when the page shows as it came).
  String translateFrom = '';
  String translateTo = '';

  /// Translated text shows on the page.
  bool translateVisible = false;

  /// The translator is loaded (the first translation downloads and starts it).
  bool translateEngineReady = false;
  String translateError = '';

  /// A translation was asked for and shows (or is on its way).
  bool get translated => translateTo.isNotEmpty;

  /// Search query sent with the next Startpage load (POST search), so the
  /// history entry can show it even though the URL doesn't.
  String? pendingQuery;

  /// Query of the Startpage results page currently shown, if any.
  String? query;

  /// The engine's session state (back/forward history, scroll), for
  /// session restore. Never set for private tabs.
  String sessionState = '';

  /// Nothing loaded yet: the new tab page shows instead of a web page.
  bool get blank => (url.isEmpty || url == 'about:blank') && query == null;

  String get label =>
      title.isNotEmpty && !blank ? title : (blank ? 'New tab' : url);
}

/// Dart side of the `bacchus/browser` channel (BrowserChannel.kt): tabs and
/// navigation. Getters like [url] refer to the selected tab.
class BrowserController extends ChangeNotifier {
  BrowserController({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('bacchus/browser') {
    _channel.setMethodCallHandler(_onEvent);
  }

  final MethodChannel _channel;
  final Map<int, TabState> _tabs = {};
  int? _activeId;

  List<TabState> get tabs => _tabs.values.toList();
  TabState? get active => _activeId == null ? null : _tabs[_activeId];
  TabState? tab(int id) => _tabs[id];

  String get url => active?.url ?? '';
  String get title => active?.title ?? '';
  int get progress => active?.progress ?? 0;
  bool get loading => active?.loading ?? false;
  bool get canGoBack => active?.canGoBack ?? false;
  bool get canGoForward => active?.canGoForward ?? false;

  /// Called for every popup the engine blocked.
  void Function(PopupRequest request)? onPopup;

  /// Called when a tab starts loading a page.
  void Function(TabState tab)? onPageStarted;

  /// Called when a tab finished loading a page (for history).
  void Function(TabState tab)? onPageLoaded;

  /// Raw report from the dev self-test page (JSON).
  void Function(String json)? onSelfTestReport;

  /// Every engine event, for the self-test debug log.
  void Function(String event, Object? arg)? onEvent;

  /// Asked before every top-level http(s) load; return false to block it.
  Future<bool> Function(int tab, String url)? onCheckLoad;

  /// Saved logins for a domain, for autofill (from the vault).
  Future<List<Map<String, Object?>>> Function(String domain)? onLoginFetch;

  /// Several logins fit a form: return the chosen guid, or null.
  Future<String?> Function(int tab, List<Map<String, dynamic>> options)?
  onLoginSelect;

  /// A login form was submitted with these credentials.
  void Function(int tab, Map<String, dynamic> login)? onLoginSave;

  /// Status reports from the Shields extension.
  void Function(Map<String, dynamic> status)? onShieldsStatus;

  /// Dark mode status from the extension (answer to [darkStatus]).
  void Function(Map<String, dynamic> status)? onDarkStatus;

  /// A physical keyboard was connected (true) or disconnected (false).
  void Function(bool connected)? onPhysicalKeyboard;

  /// A tab is about to close (for the recently closed list).
  void Function(TabState tab)? onTabClosed;

  /// A tab's session state changed (back/forward history, scroll).
  void Function(TabState tab)? onSessionState;

  /// More requests were blocked in a tab (for the daily count).
  void Function(TabState tab, int more)? onBlockedMore;

  /// Whether [url] should load as a desktop site in a normal or private tab
  /// (remembered per site, see SitePrefs). Asked before every top-level load
  /// and when a tab opens.
  bool Function(String url, bool private)? desktopFor;

  /// A keyboard shortcut (see MainActivity.shortcutFor), by action name.
  void Function(String action)? onShortcut;

  /// Pull down to reload: how far, as a share of the pull distance (1 or
  /// more reloads on release), and the release itself.
  void Function(double progress)? onPull;
  void Function(bool refresh)? onPullRelease;

  /// Long-press or right-click on a link, image or media in a page.
  void Function(TabState tab, ContextTarget target)? onContextMenu;

  /// A tab started or stopped playing sound, or its mixer volume changed.
  void Function(TabState tab)? onMedia;

  /// What media.js in a tab's frame reported (count, volumes; for checks).
  void Function(TabState tab, Map<String, dynamic> report)? onMediaReport;

  /// Reader view state changed for a tab (readerable, on, error).
  void Function(TabState tab)? onReader;

  /// Translation state changed for a tab.
  void Function(TabState tab)? onTranslate;

  /// Download events (onDownloadStart/Progress/Done/Failed) with their data.
  void Function(String event, Map<String, dynamic> data)? onDownload;

  /// Small screenshots of tabs for the card view, in memory only (never
  /// saved, private tabs included), each taken when its tab was last shown.
  final Map<int, Uint8List> _previews = {};
  Uint8List? preview(int id) => _previews[id];

  /// Takes a preview of the tab shown now. Blank pages and failures keep
  /// the old one.
  Future<void> capturePreview() async {
    final t = active;
    if (t == null || t.blank) return;
    try {
      final bytes = await _channel
          .invokeMethod<Uint8List>('tabPreview', {'tab': t.id})
          .timeout(const Duration(seconds: 2));
      if (bytes != null && bytes.isNotEmpty && _tabs.containsKey(t.id)) {
        _previews[t.id] = bytes;
      }
    } on Object {
      // No preview; the card shows the site instead.
    }
  }

  /// Opens a tab. With [state] (a saved session state, normal tabs only)
  /// the tab gets its old back/forward history back; it is only loaded once
  /// it is first selected.
  Future<int> newTab({
    bool private = false,
    String? url,
    bool select = true,
    String? state,
    String? title,
  }) async {
    if (select) await capturePreview();
    final desktop = url != null && url.startsWith('http')
        ? desktopFor?.call(url, private) ?? false
        : false;
    final id = await _channel.invokeMethod<int>('newTab', {
      'private': private,
      'url': url,
      'select': select,
      if (desktop) 'desktop': true,
      if (state != null && state.isNotEmpty && !private) 'state': state,
    });
    final t = TabState(id!, private: private)..desktop = desktop;
    if (url != null) t.url = url;
    if (title != null) t.title = title;
    if (state != null && !private) t.sessionState = state;
    _tabs[id] = t;
    if (select) _activeId = id;
    notifyListeners();
    return id;
  }

  Future<void> closeTab(int id) async {
    final t = _tabs[id];
    if (t != null) onTabClosed?.call(t);
    await _channel.invokeMethod('closeTab', {'tab': id});
    final closed = _tabs.remove(id);
    _previews.remove(id);
    if (_activeId == id) {
      // Prefer another tab of the same kind, else any tab.
      final same = _tabs.values.where((t) => t.private == closed?.private);
      final next = same.isNotEmpty
          ? same.last
          : (_tabs.isEmpty ? null : _tabs.values.last);
      _activeId = null;
      if (next != null) await selectTab(next.id);
    }
    notifyListeners();
  }

  Future<void> selectTab(int id) async {
    if (id != _activeId) await capturePreview();
    await _channel.invokeMethod('selectTab', {'tab': id});
    _activeId = id;
    notifyListeners();
  }

  /// Loads [url] in [tab] (default: selected tab). [query] marks a search, so
  /// history can show it.
  Future<void> load(String url, {int? tab, String? query}) {
    final t = _tabs[tab ?? _activeId];
    t?.pendingQuery = query;
    return _channel.invokeMethod('load', {'tab': tab ?? _activeId, 'url': url});
  }

  Future<void> back() => _channel.invokeMethod('back', {'tab': _activeId});
  Future<void> forward() =>
      _channel.invokeMethod('forward', {'tab': _activeId});
  Future<void> reload() => _channel.invokeMethod('reload', {'tab': _activeId});
  Future<void> stop() => _channel.invokeMethod('stop', {'tab': _activeId});

  /// Desktop site on or off for [tab], then loads [url] (e.g. the address
  /// without "m.") or reloads.
  Future<void> setDesktop(int tab, bool on, {String? url}) async {
    await _channel.invokeMethod('setDesktop', {
      'tab': tab,
      'on': on,
      'url': ?url,
    });
    _tabs[tab]?.desktop = on;
    notifyListeners();
  }

  /// Finds [text] in the page (again: the next match; [backwards]: the
  /// previous one), highlighting all matches.
  Future<FindResult> find(String text, {bool backwards = false}) async {
    final m = await _channel.invokeMethod<Map>('find', {
      'tab': _activeId,
      'text': text,
      'backwards': backwards,
    });
    return FindResult(
      found: m?['found'] == true,
      current: (m?['current'] as int?) ?? 0,
      total: (m?['total'] as int?) ?? 0,
    );
  }

  /// Removes the find highlights.
  Future<void> findClear({int? tab}) =>
      _channel.invokeMethod('findClear', {'tab': tab ?? _activeId});

  /// Pull to reload distance in dp; 0 turns it off.
  Future<void> setPullDistance(int dp) =>
      _channel.invokeMethod('setPullDistance', {'dp': dp});

  // ---- translation ----

  /// Translates [tab]'s page from [from] to [to] (BCP 47), downloading the
  /// models first when needed.
  Future<void> translatePage(int tab, String from, String to) => _channel
      .invokeMethod('translatePage', {'tab': tab, 'from': from, 'to': to});

  Future<void> translateRestore(int tab) =>
      _channel.invokeMethod('translateRestore', {'tab': tab});

  /// "Never translate this site" for [tab]'s site.
  Future<bool> translateNeverSite(int tab) async =>
      await _channel.invokeMethod<bool>('translateNeverSite', {'tab': tab}) ??
      false;

  Future<void> translateSetNeverSite(int tab, bool never) => _channel
      .invokeMethod('translateSetNeverSite', {'tab': tab, 'never': never});

  /// Engine support, preferred languages and the languages there are.
  Future<TranslateInfo> translateInfo() async => TranslateInfo.fromMap(
    await _channel.invokeMethod<Map>('translateInfo') ?? const {},
  );

  /// Language models: downloaded or not, and their size.
  Future<List<TranslateModel>> translateModels() async => [
    for (final m
        in await _channel.invokeMethod<List>('translateModels') ?? const [])
      TranslateModel.fromMap(Map<String, dynamic>.from(m as Map)),
  ];

  /// Downloads or deletes ([download] false) the models of [language], or
  /// every model when [language] is null.
  Future<void> translateModel(String? language, {required bool download}) =>
      _channel.invokeMethod('translateModel', {
        'language': language,
        'op': download ? 'download' : 'delete',
        'level': language == null ? 'all' : 'language',
      });

  /// Bytes translating [from] to [to] would download first (0: nothing).
  Future<int> translateDownloadSize(String from, String to) async =>
      await _channel.invokeMethod<int>('translateDownloadSize', {
        'from': from,
        'to': to,
      }) ??
      0;

  /// Per language: 'always', 'offer' or 'never'.
  Future<Map<String, String>> translateLanguageSettings() async {
    final m = await _channel.invokeMethod<Map>('translateLanguageSettings');
    return {for (final e in (m ?? const {}).entries) '${e.key}': '${e.value}'};
  }

  Future<void> translateSetLanguage(String language, String setting) =>
      _channel.invokeMethod('translateSetLanguage', {
        'language': language,
        'setting': setting,
      });

  Future<List<String>> translateNeverSites() async => [
    for (final s
        in await _channel.invokeMethod<List>('translateNeverSites') ?? const [])
      '$s',
  ];

  Future<void> translateSetNeverSiteFor(String origin, bool never) =>
      _channel.invokeMethod('translateSetNeverSiteFor', {
        'origin': origin,
        'never': never,
      });

  // ---- reader view ----

  /// Shows [tab]'s page in reader view with [style] (font, size, width,
  /// theme); false if the page can't take it (not an article any more).
  Future<bool> readerShow(int tab, Map<String, Object> style) async =>
      await _channel.invokeMethod<bool>('readerShow', {
        'tab': tab,
        'style': style,
      }) ??
      false;

  Future<bool> readerStyle(int tab, Map<String, Object> style) async =>
      await _channel.invokeMethod<bool>('readerStyle', {
        'tab': tab,
        'style': style,
      }) ??
      false;

  Future<bool> readerHide(int tab) async =>
      await _channel.invokeMethod<bool>('readerHide', {'tab': tab}) ?? false;

  /// Asks for a fresh reader state ([onReader]); false if not readerable.
  Future<bool> readerState(int tab) async =>
      await _channel.invokeMethod<bool>('readerState', {'tab': tab}) ?? false;

  // ---- audio mixer ----

  /// Tabs with sound the mixer can control, playing ones first.
  List<TabState> get soundTabs {
    final list = _tabs.values.where((t) => t.mediaActive).toList();
    list.sort((a, b) => (b.playing ? 1 : 0) - (a.playing ? 1 : 0));
    return list;
  }

  bool get anyPlaying => _tabs.values.any((t) => t.playing);

  /// Mixer volume for [tab], 0 to 100.
  Future<void> setVolume(int tab, int volume) async {
    final v = volume.clamp(0, 100);
    _tabs[tab]?.volume = v;
    notifyListeners();
    await _channel.invokeMethod('mediaVolume', {'tab': tab, 'volume': v});
  }

  Future<void> setMuted(int tab, bool muted) async {
    _tabs[tab]?.muted = muted;
    notifyListeners();
    await _channel.invokeMethod('mediaMute', {'tab': tab, 'muted': muted});
  }

  /// 'play', 'pause' or 'stop' for [tab]'s media.
  Future<void> mediaControl(int tab, String action) =>
      _channel.invokeMethod('mediaControl', {'tab': tab, 'action': action});

  /// Pauses every tab (leaving Bacchus with background playback off).
  Future<void> pauseAllMedia() => _channel.invokeMethod('mediaPauseAll');

  Future<void> mediaConfig({
    required bool multiple,
    required bool background,
    required String floating,
  }) => _channel.invokeMethod('mediaConfig', {
    'multiple': multiple,
    'background': background,
    'floating': floating,
  });

  /// Asks [tab]'s media frames to report ([onMediaReport]); returns how many
  /// frames are connected.
  Future<int> mediaReport(int tab) async =>
      await _channel.invokeMethod<int>('mediaReport', {'tab': tab}) ?? 0;

  /// What the media notification shows for a tab (title, text, lockScreen).
  Future<Map<String, String>> mediaNotice({
    required bool private,
    required String title,
    required String site,
  }) async {
    final m = await _channel.invokeMethod<Map>('mediaNotice', {
      'private': private,
      'title': title,
      'site': site,
    });
    return {for (final e in (m ?? const {}).entries) '${e.key}': '${e.value}'};
  }

  /// "Display over other apps" is allowed (for the floating button).
  Future<bool> canDrawOverlays() async =>
      await _channel.invokeMethod<bool>('canDrawOverlays') ?? false;

  /// Opens Android's "Display over other apps" screen for Bacchus.
  Future<bool> askOverlay() async =>
      await _channel.invokeMethod<bool>('askOverlay') ?? false;

  Future<void> shieldsConfig({
    required bool enabled,
    required List<String> shieldsOff,
  }) => _channel.invokeMethod('shieldsConfig', {
    'enabled': enabled,
    'shieldsOff': shieldsOff,
  });

  /// Closes every tab and clears all web data in the engine.
  Future<void> burn() async {
    await _channel.invokeMethod('burn');
    _tabs.clear();
    _previews.clear();
    _activeId = null;
    notifyListeners();
  }

  /// Clears cookies, storage and cache of one site (base domain).
  Future<void> forgetSite(String host) =>
      _channel.invokeMethod('forgetSite', {'host': host});

  /// Returns true if a physical keyboard is connected.
  Future<bool> setBuiltInKeyboard(bool on) async =>
      await _channel.invokeMethod<bool>('setBuiltInKeyboard', {'on': on}) ??
      false;

  /// Types [text] into the page's focused input. True when the page took it.
  Future<bool> kbCommit(String text) async =>
      await _channel.invokeMethod<bool>('kbCommit', {
        'tab': _activeId,
        'text': text,
      }) ??
      false;
  Future<void> kbDelete() =>
      _channel.invokeMethod('kbDelete', {'tab': _activeId});

  /// Text before the caret in the page's focused input (up to 1000 units).
  Future<String> kbBefore() async =>
      await _channel.invokeMethod<String>('kbBefore', {'tab': _activeId}) ?? '';

  /// Selects [chars] UTF-16 units before where the caret was when
  /// [kbBefore] was read; 0 puts the caret back. kbDelete then deletes it.
  Future<bool> kbSelectBack(int chars) async =>
      await _channel.invokeMethod<bool>('kbSelectBack', {
        'tab': _activeId,
        'chars': chars,
      }) ??
      false;
  Future<void> kbEnter() =>
      _channel.invokeMethod('kbEnter', {'tab': _activeId});

  /// Hides the built-in keyboard for the page without blurring the input.
  void hidePageKeyboard() {
    active?.keyboard = false;
    notifyListeners();
  }

  Future<void> darkConfig(Map<String, Object?> config) =>
      _channel.invokeMethod('darkConfig', config);

  /// Asks the dark mode extension what each page did ([onDarkStatus]).
  Future<void> darkStatus() => _channel.invokeMethod('darkStatus');

  /// Switches the blocking engine ('shields' or 'ubo'). Returns the engine
  /// now active and an error message if the switch failed.
  Future<({String engine, String? error})> setBlockingEngine(
    String engine,
  ) async {
    final m = await _channel.invokeMethod<Map>('blockingEngine', {
      'engine': engine,
    });
    return (
      engine: (m?['engine'] as String?) ?? 'shields',
      error: m?['error'] as String?,
    );
  }

  /// The bundled uBlock Origin's dashboard page, once it is installed.
  Future<String?> uboDashboard() =>
      _channel.invokeMethod<String>('uboDashboard');
  Future<void> shieldsUpdate() => _channel.invokeMethod('shieldsUpdate');
  Future<void> shieldsStatus() => _channel.invokeMethod('shieldsStatus');

  /// What Shields would do with a request (self-test), as JSON text.
  Future<String> shieldsCheck(String url, String source, String type) async =>
      await _channel.invokeMethod<String>('shieldsCheck', {
        'url': url,
        'source': source,
        'type': type,
      }) ??
      '';

  Future<void> downloadCancel(int id) =>
      _channel.invokeMethod('downloadCancel', {'id': id});
  Future<void> downloadDiscard(int id) =>
      _channel.invokeMethod('downloadDiscard', {'id': id});

  /// GET [url] through Gecko's network stack (encrypted DNS, no cookies).
  Future<({int status, String body})> fetch(
    String url, {
    Map<String, String>? headers,
    int? maxBytes,
  }) async {
    final m = await _channel.invokeMethod<Map>('fetch', {
      'url': url,
      'headers': headers,
      'maxBytes': maxBytes,
    });
    return (status: m!['status'] as int, body: m['body'] as String);
  }

  Future<Map<String, Object?>> deviceInfo() async {
    final m = await _channel.invokeMethod<Map>('deviceInfo');
    return Map<String, Object?>.from(m ?? const {});
  }

  Future<Object?> _onEvent(MethodCall call) async {
    final args = Map<String, dynamic>.from(call.arguments as Map);
    if (call.method.startsWith('onDownload')) {
      onEvent?.call(call.method, args);
      onDownload?.call(call.method, args);
      return null;
    }
    if (call.method == 'onPhysicalKeyboard') {
      onEvent?.call(call.method, args);
      onPhysicalKeyboard?.call(args['value'] == true);
      return null;
    }
    if (call.method == 'onDarkStatus') {
      onEvent?.call(call.method, args);
      onDarkStatus?.call(args);
      return null;
    }
    if (call.method == 'onShieldsStatus') {
      onEvent?.call(call.method, args);
      onShieldsStatus?.call(args);
      return null;
    }
    if (call.method == 'loginFetch') {
      try {
        return await onLoginFetch?.call(args['value'] as String) ?? const [];
      } on Object {
        return const [];
      }
    }
    if (call.method == 'loginSelect') {
      final opts = (args['value'] as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      try {
        return await onLoginSelect?.call(args['tab'] as int, opts);
      } on Object {
        return null;
      }
    }
    if (call.method == 'onLoginSave') {
      onLoginSave?.call(
        args['tab'] as int,
        Map<String, dynamic>.from(args['value'] as Map),
      );
      return null;
    }
    if (call.method == 'checkLoad') {
      final tabId = args['tab'] as int;
      final url = args['value'] as String;
      final check = onCheckLoad;
      var allow = true;
      if (check != null) {
        try {
          allow = await check(tabId, url);
        } on Object {
          allow = true;
        }
      }
      final t = _tabs[tabId];
      final want = desktopFor;
      if (want == null || t == null) return allow;
      bool desktop;
      try {
        desktop = want(url, t.private);
      } on Object {
        return allow;
      }
      if (allow) t.desktop = desktop;
      return {'allow': allow, 'desktop': desktop};
    }
    switch (call.method) {
      case 'onShortcut':
        onShortcut?.call(args['value'] as String);
        return null;
      case 'onPull':
        onPull?.call((args['value'] as num).toDouble());
        return null;
      case 'onPullRelease':
        onPullRelease?.call(args['value'] == true);
        return null;
    }
    final id = args['tab'] as int;
    final value = args['value'];
    if (call.method != 'onSelfTestReport' && call.method != 'onSessionState') {
      onEvent?.call(call.method, value);
    }
    final t = _tabs[id];
    if (t == null) return null;
    switch (call.method) {
      case 'onSessionState':
        if (t.private) return null;
        t.sessionState = value as String;
        onSessionState?.call(t);
        return null;
      case 'onSelfTestReport':
        onSelfTestReport?.call(value as String);
        return null;
      case 'onAlert':
        return null;
      case 'onPageStart':
        t.url = value as String;
        t.loading = true;
        t.readerable = false;
        t.readerOn = false;
        t.readerError = '';
        t.translateExpected = false;
        t.translateFrom = '';
        t.translateTo = '';
        t.translateVisible = false;
        t.translateError = '';
        if (Uri.tryParse(t.url)?.host == 'www.startpage.com' &&
            t.url.contains('/sp/search')) {
          if (t.pendingQuery != null) t.query = t.pendingQuery;
        } else if (!t.url.startsWith('data:')) {
          t.query = null;
        }
        if (!t.url.startsWith('data:')) t.pendingQuery = null;
        t.blocked = 0;
        onPageStarted?.call(t);
      case 'onLocation':
        // Where the tab really is: after redirects, the https upgrade,
        // stripped tracking tags, and in-page navigations.
        final url = value as String;
        if (url.isEmpty || url == t.url) return null;
        t.url = url;
        if (!url.startsWith('data:') &&
            !(Uri.tryParse(url)?.host == 'www.startpage.com' &&
                url.contains('/sp/search'))) {
          t.query = null;
        }
      case 'onPageStop':
        t.loading = false;
        onPageLoaded?.call(t);
      case 'onProgress':
        t.progress = value as int;
      case 'onCanGoBack':
        t.canGoBack = value as bool;
      case 'onCanGoForward':
        t.canGoForward = value as bool;
      case 'onKeyboard':
        t.keyboard = value as bool;
      case 'onBlocked':
        final n = value as int;
        // The count starts again with each page.
        final more = n >= t.blocked ? n - t.blocked : n;
        t.blocked = n;
        if (more > 0) onBlockedMore?.call(t, more);
      case 'onTitle':
        t.title = value as String;
      case 'onMedia':
        final m = Map<String, dynamic>.from(value as Map);
        t.mediaActive = m['active'] == true;
        t.playing = m['playing'] == true;
        t.mediaTitle = (m['title'] as String?) ?? '';
        t.volume = (m['volume'] as int?) ?? t.volume;
        t.muted = m['muted'] == true;
        onMedia?.call(t);
      case 'onTranslate':
        final m = Map<String, dynamic>.from(value as Map);
        if (m['expected'] == true || m['offer'] == true) {
          t.translateExpected = true;
        } else {
          t.translateFrom = (m['from'] as String?) ?? '';
          t.translateTo = (m['to'] as String?) ?? '';
          t.translateVisible = m['visible'] == true;
          t.translateEngineReady = m['engineReady'] == true;
          t.translateError = (m['error'] as String?) ?? '';
          final doc = (m['docLang'] as String?) ?? '';
          if (doc.isNotEmpty) t.translateDocLang = doc;
          final user = (m['userLang'] as String?) ?? '';
          if (user.isNotEmpty) t.translateUserLang = user;
          t.translateSupported = m['supported'] == true;
          // A page in another language that Gecko can translate.
          if (doc.isNotEmpty &&
              user.isNotEmpty &&
              t.translateSupported &&
              baseLanguage(doc) != baseLanguage(user)) {
            t.translateExpected = true;
          }
        }
        onTranslate?.call(t);
      case 'onReader':
        final m = Map<String, dynamic>.from(value as Map);
        t.readerable = m['readerable'] == true;
        t.readerOn = m['on'] == true;
        t.readerError = (m['error'] as String?) ?? '';
        onReader?.call(t);
      case 'onMediaReport':
        onMediaReport?.call(t, Map<String, dynamic>.from(value as Map));
        return null;
      case 'onContextMenu':
        final m = Map<String, dynamic>.from(value as Map);
        onContextMenu?.call(t, ContextTarget.fromMap(m));
        return null;
      case 'onPopupBlocked':
        final m = Map<String, dynamic>.from(value as Map);
        onPopup?.call(
          PopupRequest(id, m['opener'] as String, m['target'] as String),
        );
        return null;
    }
    notifyListeners();
    return null;
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    super.dispose();
  }
}

/// What was long-pressed in a page.
class ContextTarget {
  const ContextTarget({
    this.link,
    this.src,
    this.type = 'none',
    this.title,
    this.alt,
    this.text,
  });

  factory ContextTarget.fromMap(Map<String, dynamic> m) {
    String? s(String k) {
      final v = m[k];
      return v is String && v.isNotEmpty ? v : null;
    }

    return ContextTarget(
      link: s('link'),
      src: s('src'),
      type: s('type') ?? 'none',
      title: s('title'),
      alt: s('alt'),
      text: s('text'),
    );
  }

  /// The link address, if a link was pressed.
  final String? link;

  /// The image or media address.
  final String? src;

  /// image, video, audio or none.
  final String type;
  final String? title;
  final String? alt;

  /// The link's text.
  final String? text;

  bool get isImage => type == 'image' && src != null;
  bool get isMedia => (type == 'video' || type == 'audio') && src != null;
}

/// Matches of a find in the page.
class FindResult {
  const FindResult({this.found = false, this.current = 0, this.total = 0});
  final bool found;

  /// 1-based number of the highlighted match.
  final int current;
  final int total;
}

/// "pt-BR" -> "pt": languages compared without their region.
String baseLanguage(String tag) =>
    tag.split(RegExp('[-_]')).first.toLowerCase();

/// A language Gecko's translator knows, with its name in the app language.
class TranslateLanguage {
  const TranslateLanguage(this.code, this.name);
  final String code;
  final String name;
}

/// What translation can do on this phone.
class TranslateInfo {
  const TranslateInfo({
    required this.supported,
    this.preferred = const [],
    this.from = const [],
    this.to = const [],
    this.error = '',
  });

  factory TranslateInfo.fromMap(Map<Object?, Object?> m) {
    List<TranslateLanguage> langs(Object? l) => [
      for (final e in (l as List?) ?? const [])
        TranslateLanguage('${(e as Map)['code']}', '${e['name'] ?? e['code']}'),
    ];
    return TranslateInfo(
      supported: m['supported'] == true,
      preferred: [for (final p in (m['preferred'] as List?) ?? const []) '$p'],
      from: langs(m['from']),
      to: langs(m['to']),
      error: (m['error'] as String?) ?? '',
    );
  }

  /// The translator runs on this phone (it needs a recent CPU).
  final bool supported;

  /// The user's languages, most wanted first.
  final List<String> preferred;
  final List<TranslateLanguage> from;
  final List<TranslateLanguage> to;
  final String error;

  /// Display name for [code], else the code itself.
  String name(String code) {
    for (final l in [...from, ...to]) {
      if (l.code == code) return l.name;
    }
    for (final l in [...from, ...to]) {
      if (baseLanguage(l.code) == baseLanguage(code)) return l.name;
    }
    return code;
  }
}

/// A language's models on the phone.
class TranslateModel {
  const TranslateModel({
    required this.code,
    required this.name,
    required this.downloaded,
    required this.size,
  });

  factory TranslateModel.fromMap(Map<String, dynamic> m) => TranslateModel(
    code: '${m['code'] ?? ''}',
    name: '${m['name'] ?? m['code'] ?? ''}',
    downloaded: m['downloaded'] == true,
    size: (m['size'] as num?)?.toInt() ?? 0,
  );

  final String code;
  final String name;
  final bool downloaded;

  /// Bytes, downloaded or to download.
  final int size;
}
