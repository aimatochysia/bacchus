// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'address_suggest.dart';
import 'app_lock.dart';
import 'app_settings.dart';
import 'auth.dart';
import 'core/vault.dart';
import 'vault_screen.dart';
import 'browser_controller.dart';
import 'clean_url.dart';
import 'core/native.dart';
import 'core/store.dart';
import 'downloads.dart';
import 'downloads_sheet.dart';
import 'keyboard.dart';
import 'library_screen.dart';
import 'look.dart';
import 'new_tab_page.dart';
import 'popup_chip.dart';
import 'popup_policy.dart';
import 'safety.dart';
import 'self_test.dart';
import 'self_test_sheet.dart';
import 'settings_screen.dart';
import 'shields.dart';
import 'shields_sheet.dart';
import 'mixer_sheet.dart';
import 'reader_sheet.dart';
import 'translate_sheet.dart';
import 'site_prefs.dart';
import 'tab_session.dart';
import 'tabs_sheet.dart';
import 'url_input.dart';

/// Colors for private tabs: always dark and in the private accent (deep
/// purple by default), so a private tab is obvious.
ThemeData privateThemeFor(int accent) =>
    ThemeData(colorSchemeSeed: Color(accent), brightness: Brightness.dark);

/// The toolbar and status bar colour of a private tab.
Color privateBarColor(ThemeData t) => t.colorScheme.primaryContainer;

enum _Menu {
  forward,
  reload,
  newTab,
  newPrivate,
  bookmark,
  bookmarks,
  history,
  downloads,
  passwords,
  darkMode,
  burn,
  settings,
  selfTest,
  find,
  copyAddress,
  savePdf,
  print,
  viewSource,
  desktop,
  zoom,
  mixer,
  reader,
  translate,
}

class BrowserScreen extends StatefulWidget {
  const BrowserScreen({
    super.key,
    this.controller,
    this.store,
    this.safety,
    this.settings,
    this.vault,
    this.lock,
  });

  /// Shared with the app lock; created here when not given (tests).
  final AppSettings? settings;

  /// The password vault; null when the native core isn't available.
  final VaultService? vault;
  final AppLock? lock;

  /// Injected in tests; created on demand otherwise.
  final BrowserController? controller;

  /// The encrypted store; null when it couldn't be opened (nothing is saved).
  final Store? store;

  /// Local phishing/malware lists.
  final Safety? safety;

  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen> {
  late final BrowserController _browser =
      widget.controller ?? BrowserController();
  late final AppSettings _settings =
      widget.settings ?? AppSettings(widget.store);
  late final PopupPolicy _policy = PopupPolicy(widget.store);
  late final Safety _safety = widget.safety ?? Safety(null);
  late final ShieldsController _shields = ShieldsController(
    _browser,
    _store,
    _settings,
  );
  late final DownloadsController _downloads = DownloadsController(
    _browser,
    _safety,
    _settings,
  )..onReady = _onDownloadReady;

  late final TabSession _session = TabSession(_browser, _store, _settings);

  /// Pages blocked by the safety lists, per tab, until the user moves on.
  final Map<int, ({String url, Verdict verdict})> _blocked = {};
  final _address = TextEditingController();
  final _addressFocus = FocusNode();

  PopupRequest? _pending;
  int _pendingCount = 0;
  int _silentlyBlocked = 0;
  Timer? _chipTimer;
  bool _openingTab = false;
  late final SelfTestRun _selfTest = SelfTestRun(
    _browser,
    appChecks: _appChecks,
    forceDark: (on) => _shields.pushDark(force: on),
    waitReady: _waitShieldsReady,
    shieldsStatus: _freshShieldsStatus,
  )..addListener(_onSelfTest);

  Future<String> _waitShieldsReady() async {
    final start = DateTime.now();
    for (var i = 0; i < 45 && !_shields.ready; i++) {
      try {
        await _shields.refreshStatus();
      } on Object {
        break;
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    final s = DateTime.now().difference(start).inSeconds;
    return _shields.ready
        ? 'shields ready after $s s'
        : 'shields still not ready after $s s';
  }

  Future<Map<String, dynamic>> _freshShieldsStatus() async {
    final before = _shields.status;
    final got = Completer<void>();
    void listener() {
      if (!identical(_shields.status, before) && !got.isCompleted) {
        got.complete();
      }
    }

    _shields.addListener(listener);
    try {
      await _shields.refreshStatus();
      await got.future.timeout(const Duration(seconds: 5), onTimeout: () {});
    } on Object {
      // Use what we have.
    } finally {
      _shields.removeListener(listener);
    }
    return _shields.status;
  }

  Store? get _store => widget.store;

  bool _physicalKeyboard = false;
  bool get _builtInKeyboard =>
      _settings.builtInKeyboard && !_physicalKeyboard && widget.vault != null;
  bool get _showKeyboard =>
      _builtInKeyboard &&
      (_addressFocus.hasFocus || (_browser.active?.keyboard ?? false));

  @override
  void initState() {
    super.initState();
    _browser.addListener(_onBrowserChanged);
    _backgrounds.addListener(_onBackgrounds);
    _backgrounds.load();
    _browser.onPopup = _onPopup;
    _browser.onPageLoaded = _recordVisit;
    _browser.onCheckLoad = _checkLoad;
    _browser.onLoginFetch = _loginFetch;
    _browser.onLoginSelect = _loginSelect;
    _browser.onLoginSave = _loginSave;
    _browser.onPageStarted = (t) {
      if (_blocked.remove(t.id) != null) setState(() {});
    };
    final days = _settings.historyDays;
    if (days > 0) {
      try {
        _store?.pruneHistory(days);
      } on Object {
        // Pruning again next launch is fine.
      }
    }
    _shields.push();
    // Also turns a left-over uBlock Origin off when Shields is chosen.
    _setBlockingEngine(_settings.blockingEngine, save: false);
    _syncKeyboard();
    selectAllOnFocus(_addressFocus, _address);
    _addressFocus.addListener(() {
      if (_addressFocus.hasFocus) {
        _syncKeyboard();
      } else {
        // Leaving the bar without going anywhere: show the address again.
        _address.text = displayUrl(_browser.url, query: _browser.active?.query);
      }
      setState(() {});
    });
    _browser.onPhysicalKeyboard = _onPhysicalKeyboard;
    _browser.onBlockedMore = (t, n) {
      if (!_selfTest.running) _blockedToday.add(n);
    };
    _suggest.addListener(_onSuggest);
    _browser.onShortcut = _onShortcut;
    _browser.onPull = (p) {
      if (mounted) setState(() => _pull = p);
    };
    _browser.onPullRelease = (refresh) {
      if (!mounted) return;
      setState(() => _pull = 0);
      if (refresh && _browser.active != null) {
        HapticFeedback.mediumImpact();
        _browser.reload();
      }
    };
    _browser.onContextMenu = _onContextMenu;
    _browser.desktopFor = (url, private) =>
        _prefs.desktopFor(url, private: private);
    _shields.darkExtra = () => {
      ..._prefs.extensionConfig(),
      // Dev builds: media.js may add its test tone for the emulator check.
      if (kDevBuild) 'mediaTest': true,
    };
    _browser.onMedia = _onMedia;
    _browser.onReader = _onReader;
    _settings.addListener(_syncReader);
    _settings.addListener(_syncAudio);
    _syncAudio();
    _prefs.addListener(_onPrefs);
    _settings.addListener(_syncPullDistance);
    _syncPullDistance();
    _shields.pushDark();
    _startTabs().then((_) async {
      await _updateListsIfDue();
      if (kDevBuild) await _autoSelfTest();
    });
    WidgetsBinding.instance.addObserver(_lifecycle);
  }

  late final _lifecycle = _Lifecycle(() {
    _session.flush();
    _blockedToday.flush();
    // Background playback off: leaving Bacchus stops the sound.
    if (!_settings.audioBackground && _browser.anyPlaying) {
      _browser.pauseAllMedia().catchError((Object _) {});
    }
  });

  late final AddressSuggest _suggest = AddressSuggest(
    controller: _address,
    focus: _addressFocus,
    store: _store,
    settings: _settings,
  );
  late final BlockedToday _blockedToday = BlockedToday(_settings);
  late final Backgrounds _backgrounds = Backgrounds(_settings);

  void _onSuggest() {
    if (mounted) setState(() {});
  }

  /// URL new tabs load: none (the new tab page) or the search engine home.
  String? get _newTabUrl => _settings.newTabPage ? null : _settings.homeUrl;

  void _openSuggestion(Suggestion s) {
    _addressFocus.unfocus();
    _open(s.url, s.query);
  }

  // ---- desktop site and zoom (remembered per main domain) ----

  late final SitePrefs _prefs = SitePrefs(_store, _settings);

  void _onPrefs() {
    // The dark mode extension applies the zoom in pages.
    _shields.pushDark();
    if (mounted) setState(() {});
  }

  bool get _desktopNow {
    final t = _browser.active;
    if (t == null) return false;
    return t.url.startsWith('http')
        ? _prefs.desktopFor(t.url, private: t.private)
        : t.desktop;
  }

  int get _zoomNow {
    final t = _browser.active;
    if (t == null || !t.url.startsWith('http')) return 100;
    return _prefs.zoomFor(t.url, private: t.private);
  }

  Future<void> _toggleDesktop() async {
    final t = _browser.active;
    if (t == null || !t.url.startsWith('http')) return;
    final on = !_prefs.desktopFor(t.url, private: t.private);
    _prefs.setDesktop(t.url, on, private: t.private);
    try {
      await _browser.setDesktop(t.id, on, url: on ? desktopUrl(t.url) : null);
    } on Object {
      // No engine (host tests).
    }
  }

  bool _zooming = false;

  void _zoomTo(int percent) {
    final t = _browser.active;
    if (t == null || !t.url.startsWith('http')) return;
    _prefs.setZoom(t.url, percent, private: t.private);
    setState(() => _zooming = true);
  }

  void _zoomStep({required bool zoomIn}) {
    final t = _browser.active;
    if (t == null || !t.url.startsWith('http')) return;
    _zoomTo(_prefs.step(t.url, private: t.private, zoomIn: zoomIn));
  }

  // ---- sound (audio mixer) ----

  void _syncAudio() {
    _browser
        .mediaConfig(
          multiple: _settings.audioMultiple,
          background: _settings.audioBackground,
          floating: _settings.audioFloating,
        )
        .catchError((Object _) {});
  }

  void _onMedia(TabState t) {
    // Android 13+ shows the media notification only with permission: ask
    // once, the first time a page plays sound.
    if (t.playing &&
        _settings.audioBackground &&
        !_settings.notificationsAsked) {
      _settings.notificationsAsked = true;
      const MethodChannel('bacchus/app')
          .invokeMethod<bool>('askNotifications')
          .catchError((Object _) => false);
    }
  }

  // ---- translation ----

  bool get _translateShown {
    final t = _browser.active;
    if (t == null || !t.url.startsWith('http')) return false;
    return t.translated || (t.translateExpected && _settings.translateOffer);
  }

  void _showTranslate() {
    final t = _browser.active;
    if (t == null || !mounted) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => TranslateSheet(browser: _browser, tab: t),
    );
  }

  // ---- reader view ----

  bool get _darkLook =>
      _settings.darkPages ||
      MediaQuery.platformBrightnessOf(context) == Brightness.dark;

  Map<String, Object> get _readerStyle =>
      readerStyle(_settings, dark: _darkLook);

  String _readerStyleSent = '';

  /// Settings changed: restyle every tab showing reader view.
  void _syncReader() {
    if (!mounted) return;
    final style = _readerStyle;
    final key = style.toString();
    if (key == _readerStyleSent) return;
    _readerStyleSent = key;
    for (final t in _browser.tabs.where((t) => t.readerOn)) {
      _browser.readerStyle(t.id, style).catchError((Object _) => false);
    }
  }

  void _onReader(TabState t) {
    if (t.readerError.isNotEmpty && t.id == _browser.active?.id) {
      _snack("Reader view couldn't find an article on this page");
    }
  }

  /// The reader button: shows reader view, or its controls when it shows.
  Future<void> _toggleReader() async {
    final t = _browser.active;
    if (t == null || !t.readerable) return;
    if (t.readerOn) {
      _showReaderSheet();
      return;
    }
    final style = _readerStyle;
    _readerStyleSent = style.toString();
    bool ok;
    try {
      ok = await _browser.readerShow(t.id, style);
    } on Object {
      ok = false;
    }
    if (!ok) _snack('Reader view is not available on this page any more');
  }

  void _showReaderSheet() {
    final t = _browser.active;
    if (t == null || !mounted) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => ReaderSheet(
        settings: _settings,
        onClose: () {
          Navigator.of(sheet).pop();
          _browser.readerHide(t.id).catchError((Object _) => false);
        },
      ),
    );
  }

  void _showMixer() {
    if (!mounted) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => MixerSheet(
        browser: _browser,
        onOpenTab: (t) {
          Navigator.of(sheet).pop();
          _browser.selectTab(t.id).catchError((Object _) {});
        },
      ),
    );
  }

  /// How far the page is pulled down (1 or more: reloads on release).
  double _pull = 0;
  int? _pullSent;

  void _syncPullDistance() {
    final dp = _settings.pullDistance;
    if (dp == _pullSent) return;
    _pullSent = dp;
    _browser.setPullDistance(dp).catchError((Object _) {});
  }

  // ---- find in page ----
  bool _finding = false;
  final _findText = TextEditingController();
  final _findFocus = FocusNode();
  FindResult? _found;
  int? _findTab;

  // Backspace swipe: where the caret was when it started, and (for a page)
  // the text before it, read once.
  int? _sweepCaret;
  String? _sweepBefore;
  Future<String>? _sweepRead;

  Future<void> _onSweep(int words) async {
    if (_addressFocus.hasFocus) {
      final sel = _address.selection;
      _sweepCaret ??= sel.isValid ? sel.end : _address.text.length;
      sweepController(_address, _sweepCaret!, words);
      return;
    }
    _sweepRead ??= _browser.kbBefore();
    final before = _sweepBefore ??= await _sweepRead!;
    await _browser.kbSelectBack(wordsBack(before, words));
  }

  Future<void> _onSweepEnd(int words) async {
    if (_addressFocus.hasFocus) {
      final caret = _sweepCaret;
      _sweepCaret = null;
      if (caret == null) return;
      if (words > 0) {
        editController(_address, delete: true);
      } else {
        sweepController(_address, caret, 0);
      }
      return;
    }
    final read = _sweepRead;
    _sweepRead = null;
    _sweepBefore = null;
    if (read == null) return;
    await read;
    if (words > 0) {
      await _browser.kbDelete();
    } else {
      await _browser.kbSelectBack(0);
    }
  }

  void _openFind() {
    if (_browser.active == null) return;
    _addressFocus.unfocus();
    setState(() {
      _finding = true;
      _findTab = _browser.active?.id;
    });
    _findFocus.requestFocus();
    _findText.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _findText.text.length,
    );
  }

  Future<void> _find({bool backwards = false}) async {
    final text = _findText.text;
    if (text.isEmpty) {
      _browser.findClear(tab: _findTab).catchError((Object _) {});
      setState(() => _found = null);
      return;
    }
    try {
      final r = await _browser.find(text, backwards: backwards);
      if (mounted && _finding && _findText.text == text) {
        setState(() => _found = r);
      }
    } on Object {
      if (mounted) setState(() => _found = const FindResult());
    }
  }

  void _closeFind() {
    if (!_finding) return;
    _browser.findClear(tab: _findTab).catchError((Object _) {});
    _findFocus.unfocus();
    setState(() {
      _finding = false;
      _found = null;
      _findTab = null;
    });
  }

  // ---- keyboard shortcuts ----

  /// Smoke test hook: told about each shortcut after it ran.
  void Function(String action)? _shortcutRan;

  /// Tabs of the same kind (normal or private) as the selected one, in order.
  List<TabState> get _sameKindTabs {
    final private = _browser.active?.private ?? false;
    return _browser.tabs.where((t) => t.private == private).toList();
  }

  Future<void> _onShortcut(String action) async {
    if (!mounted) return;
    // Only while the browser itself is in front, not under a sheet or a
    // settings screen.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final active = _browser.active;
    try {
      switch (action) {
        case 'newTab':
          await _browser.newTab(url: _newTabUrl);
        case 'newPrivateTab':
          await _browser.newTab(url: _newTabUrl, private: true);
        case 'closeTab':
          if (active != null) await _browser.closeTab(active.id);
        case 'reopenTab':
          await _session.reopen();
        case 'nextTab' || 'prevTab':
          final same = _sameKindTabs;
          if (active == null || same.length < 2) break;
          final i = same.indexWhere((t) => t.id == active.id);
          final step = action == 'nextTab' ? 1 : -1;
          await _browser.selectTab(same[(i + step) % same.length].id);
        case 'tabLast':
          final same = _sameKindTabs;
          if (same.isNotEmpty) await _browser.selectTab(same.last.id);
        case 'reload':
          if (active != null) await _browser.reload();
        case 'find':
          _openFind();
        case 'address':
          _closeFind();
          _addressFocus.requestFocus();
          _address.selection = TextSelection(
            baseOffset: 0,
            extentOffset: _address.text.length,
          );
        case 'back':
          if (_browser.canGoBack) await _browser.back();
        case 'forward':
          if (_browser.canGoForward) await _browser.forward();
        case 'history':
          _onMenu(_Menu.history);
        case 'downloads':
          _onMenu(_Menu.downloads);
        case 'bookmarks':
          _onMenu(_Menu.bookmarks);
        case 'bookmark':
          if (_canBookmark) _toggleBookmark();
        case 'zoomIn':
          _zoomStep(zoomIn: true);
        case 'zoomOut':
          _zoomStep(zoomIn: false);
        case 'zoomReset':
          _zoomTo(100);
        case 'mixer':
          _showMixer();
        default:
          // The media notification: show the tab that plays.
          if (action.startsWith('select:')) {
            final id = int.tryParse(action.substring(7));
            if (id != null && _browser.tab(id) != null) {
              await _browser.selectTab(id);
            }
            break;
          }
          if (action.startsWith('tab')) {
            final n = int.tryParse(action.substring(3));
            final same = _sameKindTabs;
            if (n != null && n >= 1 && n <= same.length) {
              await _browser.selectTab(same[n - 1].id);
            }
          }
      }
    } on Object {
      // No engine (tests on the host) or the tab went away meanwhile.
    }
    _shortcutRan?.call(action);
  }

  bool get _canBookmark => _store != null && _browser.url.startsWith('http');

  // ---- system back ----

  /// Back: first leaves the address bar or find bar, then goes back a page.
  /// On a tab's first page it closes the tab, or Bacchus with the last one.
  Future<void> _onSystemBack() async {
    if (_addressFocus.hasFocus) {
      _addressFocus.unfocus();
      return;
    }
    if (_finding) {
      _closeFind();
      return;
    }
    final active = _browser.active;
    if (active != null && active.readerOn) {
      await _browser.readerHide(active.id).catchError((Object _) => false);
      return;
    }
    if (active != null && _blocked.containsKey(active.id)) {
      setState(() => _blocked.remove(active.id));
      return;
    }
    if (_browser.canGoBack) {
      await _browser.back();
      return;
    }
    if (active != null && _browser.tabs.length > 1) {
      await _browser.closeTab(active.id);
      return;
    }
    await SystemNavigator.pop();
  }

  // ---- page actions ----

  static const _app = MethodChannel('bacchus/app');

  String get _pageName {
    final t = _browser.active;
    if (t == null) return 'page';
    final title = t.title.trim();
    return title.isNotEmpty ? title : (Uri.tryParse(t.url)?.host ?? 'page');
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _copy(String url, {String what = 'Address'}) async {
    final clean = cleanUrl(url);
    await Clipboard.setData(ClipboardData(text: clean));
    _snack(
      clean != url ? '$what copied, without tracking tags' : '$what copied',
    );
  }

  Future<void> _savePdf() async {
    final t = _browser.active;
    if (t == null) return;
    try {
      final saved = await _app.invokeMethod<bool>('savePagePdf', {
        'tab': t.id,
        'name': _pageName,
      });
      if (saved == true) _snack('Saved as PDF');
    } on Object catch (e) {
      _snack(
        'Could not save the page: ${e is PlatformException ? e.message : e}',
      );
    }
  }

  Future<void> _printPage() async {
    final t = _browser.active;
    if (t == null) return;
    try {
      await _app.invokeMethod<void>('printPage', {
        'tab': t.id,
        'name': _pageName,
      });
    } on Object catch (e) {
      _snack(
        'Could not print the page: ${e is PlatformException ? e.message : e}',
      );
    }
  }

  void _viewSource() {
    final url = _browser.url;
    if (!url.startsWith('http')) return;
    _browser.newTab(
      url: 'view-source:$url',
      private: _browser.active?.private ?? false,
    );
  }

  // ---- long-press menu ----

  void _onContextMenu(TabState tab, ContextTarget c) {
    if (!mounted || tab.id != _browser.active?.id) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final link = c.link;
    final media = c.isImage || c.isMedia ? c.src : null;
    final linkOk = link != null && !link.startsWith('javascript:');
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) {
        void go(VoidCallback f) {
          Navigator.pop(sheet);
          f();
        }

        Widget item(IconData icon, String label, VoidCallback f) => ListTile(
          dense: true,
          leading: Icon(icon, size: 20),
          title: Text(label),
          onTap: () => go(f),
        );
        final head = linkOk ? link : media;
        final scheme = Theme.of(sheet).colorScheme;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheet).height * 0.8,
            ),
            child: ListView(
              shrinkWrap: true,
              children: [
                if (head != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if ((c.text ?? c.title ?? c.alt) case final t?)
                          Text(
                            t,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(sheet).textTheme.titleSmall,
                          ),
                        Text(
                          head,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                if (linkOk) ...[
                  item(
                    Icons.open_in_new,
                    tab.private ? 'Open in new private tab' : 'Open in new tab',
                    () => _browser.newTab(url: link, private: tab.private),
                  ),
                  item(Icons.tab_unselected, 'Open in background tab', () {
                    _browser.newTab(
                      url: link,
                      private: tab.private,
                      select: false,
                    );
                    _snack('Opened in a background tab');
                  }),
                  if (!tab.private)
                    item(
                      Icons.masks_outlined,
                      'Open in private tab',
                      () => _browser.newTab(url: link, private: true),
                    ),
                  item(
                    Icons.link,
                    'Copy link',
                    () => _copy(link, what: 'Link'),
                  ),
                  if (_store != null && link.startsWith('http'))
                    item(
                      Icons.bookmark_add_outlined,
                      'Add link to bookmarks',
                      () {
                        try {
                          _store!.addBookmark(
                            cleanUrl(link),
                            c.text ?? c.title ?? link,
                          );
                          _snack('Link bookmarked');
                        } on Object catch (e) {
                          _snack('Bookmark failed: $e');
                        }
                      },
                    ),
                ],
                if (media != null && media.startsWith('http')) ...[
                  if (linkOk) const Divider(),
                  item(
                    Icons.image_outlined,
                    c.isImage
                        ? 'Open image in new tab'
                        : 'Open media in new tab',
                    () => _browser.newTab(url: media, private: tab.private),
                  ),
                  item(
                    Icons.content_copy,
                    c.isImage ? 'Copy image address' : 'Copy media address',
                    () => _copy(media),
                  ),
                ],
                if (head != null) const Divider(),
                ..._pageItems(item),
              ],
            ),
          ),
        );
      },
    );
  }

  /// The page section of the long-press menu.
  List<Widget> _pageItems(
    Widget Function(IconData, String, VoidCallback) item,
  ) {
    final http = _browser.url.startsWith('http');
    return [
      if (_browser.canGoBack) item(Icons.arrow_back, 'Back', _browser.back),
      if (_browser.canGoForward)
        item(Icons.arrow_forward, 'Forward', _browser.forward),
      item(Icons.refresh, 'Reload', _browser.reload),
      if (http) ...[
        item(
          Icons.content_copy,
          'Copy clean page address',
          () => _copy(_browser.url),
        ),
        if (_canBookmark && _currentBookmark() == null)
          item(Icons.bookmark_add_outlined, 'Add bookmark', _toggleBookmark),
        item(Icons.picture_as_pdf_outlined, 'Save as PDF (offline)', _savePdf),
        item(Icons.print_outlined, 'Print', _printPage),
        item(Icons.code, 'View page source', _viewSource),
      ],
    ];
  }

  /// First tabs: with "Burn when leaving" on, every start is a clean one;
  /// otherwise the saved tabs come back (or one fresh tab).
  Future<void> _startTabs() async {
    _openingTab = true;
    try {
      if (_settings.burnOnExit) {
        await _burnNow(bookmarks: false, vault: false);
      } else {
        if (kDevBuild) {
          // ignore: avoid_print
          print('BACCHUS_TABS restoring');
        }
        _restoredTabs = await _session.restore();
        if (kDevBuild) {
          // ignore: avoid_print
          print('BACCHUS_TABS restore returned $_restoredTabs');
        }
      }
    } on Object {
      // No engine (tests on the host).
    } finally {
      _openingTab = false;
    }
    _syncBurnOnExit();
    await _ensureTab();
  }

  /// How many tabs came back at start (for the smoke test).
  int _restoredTabs = 0;

  void _syncBurnOnExit() {
    const MethodChannel('bacchus/app')
        .invokeMethod('setBurnOnExit', {'on': _settings.burnOnExit})
        .catchError((Object _) => null);
  }

  /// After the report (so a crash can't lose it): load YouTube, a heavy page
  /// with many scriptlets, and log whether it finishes loading and what
  /// Shields injected. tool/smoke.sh waits for BACCHUS_YT_END.
  Future<void> _heavyPageCheck() async {
    void log(String m) {
      // ignore: avoid_print
      print('BACCHUS_YT $m');
    }

    final start = DateTime.now();
    final stopped = Completer<void>();
    var wasLoading = false;
    void listener() {
      // Only YouTube's own load counts (a restored tab may still be loading).
      if (wasLoading &&
          !_browser.loading &&
          _browser.url.contains('youtube.com') &&
          !stopped.isCompleted) {
        stopped.complete();
      }
      wasLoading = _browser.loading;
    }

    _browser.addListener(listener);
    try {
      await _browser.load('https://www.youtube.com/');
      await stopped.future.timeout(
        const Duration(seconds: 90),
        onTimeout: () => log('page still loading after 90 s'),
      );
      log(
        'loaded ${_browser.url} after ${DateTime.now().difference(start).inSeconds} s',
      );
      await Future<void>.delayed(const Duration(seconds: 10));
      final st = await _freshShieldsStatus();
      log('injection ${st['injection']}');
      log('blocked on page ${_browser.active?.blocked ?? 0}');
    } on Object catch (e) {
      log('error $e');
    } finally {
      _browser.removeListener(listener);
      log('alive after ${DateTime.now().difference(start).inSeconds} s');
      // ignore: avoid_print
      print('BACCHUS_YT_END');
    }
  }

  /// Smoke test, first half: leave three normal tabs open (the first one
  /// with a page to go back to) and save them. tool/smoke.sh then kills the
  /// app and starts it again with bacchus_tabs_check.
  Future<void> _tabsSaveCheck() async {
    void log(String m) {
      // ignore: avoid_print
      print('BACCHUS_TABS $m');
    }

    Future<bool> until(bool Function() ok, int seconds) async {
      for (var i = 0; i < seconds * 2; i++) {
        if (ok()) return true;
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      return ok();
    }

    try {
      final old = [for (final t in _browser.tabs) t.id];
      log('start, ${old.length} tab(s) open');
      final ids = <int>[];
      for (var i = 1; i <= 3; i++) {
        ids.add(
          await _browser.newTab(url: 'https://example.com/?bacchus_tab=$i'),
        );
      }
      log('opened ${ids.join(',')}');
      for (final id in old) {
        await _browser.closeTab(id);
      }
      log('closed the old tabs');
      bool loaded(int id, String part) {
        final t = _browser.tab(id);
        return t != null && t.url.contains(part) && !t.loading;
      }

      // The tab's url is set as soon as it is asked for, so wait for the
      // engine to report the page in its history too.
      if (!await until(
        () =>
            loaded(ids[0], 'bacchus_tab=1') &&
            (_browser.tab(ids[0])?.sessionState.contains('bacchus_tab=1') ??
                false),
        45,
      )) {
        log('first page did not load');
      }
      log('first page ${_browser.tab(ids[0])?.url}');
      await _browser.load('https://example.com/?bacchus_tab=1b', tab: ids[0]);
      if (!await until(() => loaded(ids[0], 'bacchus_tab=1b'), 45)) {
        log('second page did not load');
      }
      // The saved state must hold both pages (the engine can report a
      // partial state while a load is still settling).
      bool both() {
        final st = _browser.tab(ids[0])?.sessionState ?? '';
        return st.contains('bacchus_tab=1b') &&
            RegExp(r'bacchus_tab=1(?!b)').hasMatch(st);
      }

      if (!await until(both, 30)) {
        log('session state of the first tab is missing a page');
      }
      log('state ${_browser.tab(ids[0])?.sessionState.length ?? 0} chars');
      // The Cloudflare check after the restart runs on a relaxed site, as
      // a user would set it up (relaxing is read when the engine starts).
      await _shields.setFingerprintingRelaxed(_cfSite, true);
      log(
        'cf relaxed ${_shields.restartNeeded ? 'pending restart' : 'already'}',
      );
      await _browser.selectTab(ids[0]);
      _session.flush();
      final saved = _store?.tabs().open ?? const [];
      log('saved ${saved.length}: ${saved.map((t) => t.url).join(' ')}');
    } on Object catch (e) {
      log('error $e');
    } finally {
      // ignore: avoid_print
      print('BACCHUS_TABS_SAVED');
    }
  }

  /// Smoke test, second half (after the restart): report how many tabs came
  /// back and whether the selected one still has its back history.
  Future<void> _tabsRestoreCheck() async {
    void log(String m) {
      // ignore: avoid_print
      print('BACCHUS_TABS $m');
    }

    try {
      log('restored $_restoredTabs');
      log('urls ${_browser.tabs.map((t) => t.url).join(' ')}');
      log('selected ${_browser.active?.url}');
      var back = false;
      for (var i = 0; i < 90 && !back; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        back = _browser.canGoBack;
      }
      log('back $back');
      await _keysCheck(log);
      await _sitePrefsCheck(log);
      await _mediaCheck(log);
      await _readerCheck(log);
      await _translateCheck(log);
      await _lookCheck(log);
      await _typingCheck(log);
    } on Object catch (e) {
      log('error $e');
    } finally {
      // ignore: avoid_print
      print('BACCHUS_TABS_END');
    }
    // Before YouTube, which can leave the emulator swapping for minutes.
    await _cloudflareCheck();
    await _heavyPageCheck();
  }

  /// hael's own site behind Cloudflare, for the challenge check.
  static const _cfSite = 'https://disgrowth.net/';
  static const _recaptchaDemo = 'https://www.google.com/recaptcha/api2/demo';

  /// Smoke test: open a site behind Cloudflare's check and log what the tab
  /// shows for a minute (tool/smoke.sh takes screenshots meanwhile).
  /// Informational: whether the check passes depends on Cloudflare, and the
  /// CI emulator runs from a data centre address.
  Future<void> _cloudflareCheck() async {
    void log(String m) {
      // ignore: avoid_print
      print('BACCHUS_CF $m');
    }

    final start = DateTime.now();
    final seen = <String>[];
    try {
      log('rfp exempt at start ${_shields.rfpAtStart.join(',')}');
      final id = await _browser.newTab(url: _cfSite);
      log('opened $_cfSite');
      for (var i = 0; i < 60; i++) {
        final t = _browser.tab(id);
        if (t == null) break;
        final s = '${t.loading ? 'loading' : 'idle'} ${t.label} @ ${t.url}';
        if (seen.isEmpty || seen.last != s) {
          seen.add(s);
          log('${DateTime.now().difference(start).inSeconds}s $s');
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      final t = _browser.tab(id);
      log('final ${t?.label} @ ${t?.url} blocked=${t?.blocked ?? 0}');
      // Google's reCAPTCHA demo: smoke.sh checks that its frames load.
      await _browser.load(_recaptchaDemo, tab: id);
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      final r = _browser.tab(id);
      log('recaptcha ${r?.label} @ ${r?.url} blocked=${r?.blocked ?? 0}');
    } on Object catch (e) {
      log('error $e');
    } finally {
      // ignore: avoid_print
      print('BACCHUS_CF_END');
    }
  }

  /// Smoke test: tool/smoke.sh sends Ctrl+T, then Ctrl+W, from a real key
  /// event (adb input keycombination), after BACCHUS_KEYS_READY.
  Future<void> _keysCheck(void Function(String) log) async {
    final ran = <String>[];
    _shortcutRan = (a) {
      ran.add(a);
      log('keys $a tabs ${_browser.tabs.length}');
    };
    try {
      log('keys start tabs ${_browser.tabs.length}');
      // ignore: avoid_print
      print('BACCHUS_KEYS_READY');
      for (var i = 0; i < 60 && !ran.contains('closeTab'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      log('keys done ${ran.join(',')} tabs ${_browser.tabs.length}');
    } finally {
      _shortcutRan = null;
    }
  }

  /// What the dark mode extension last heard from the page whose address
  /// contains [marker] (user agent, width, zoom), or null.
  Future<Map<String, dynamic>?> _pageReport(String marker) async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      final got = Completer<Map<String, dynamic>?>();
      _browser.onDarkStatus = (st) {
        if (!got.isCompleted) got.complete(st);
      };
      Map<String, dynamic>? st;
      try {
        await _browser.darkStatus();
        st = await got.future.timeout(
          const Duration(seconds: 3),
          onTimeout: () => null,
        );
      } on Object {
        st = null;
      } finally {
        _browser.onDarkStatus = null;
      }
      for (final p in (st?['pages'] as List?) ?? const []) {
        final m = Map<String, dynamic>.from(p as Map);
        if ((m['url'] as String? ?? '').contains(marker)) return m;
      }
    }
    return null;
  }

  /// Smoke test: desktop site and zoom on a real page, read back from the
  /// page itself (user agent, layout width, CSS zoom).
  Future<void> _sitePrefsCheck(void Function(String) log) async {
    String line(Map<String, dynamic>? m) => m == null
        ? 'no report'
        : 'ua_mobile=${(m['ua'] as String? ?? '').contains('Mobile')} '
              'width=${m['width']} zoom=${m['zoom']}';
    try {
      await _browser.load('https://example.com/?bacchus_mobile=1');
      log('desktop off ${line(await _pageReport('bacchus_mobile'))}');
      await _toggleDesktop();
      await Future<void>.delayed(const Duration(seconds: 2));
      await _browser.load('https://example.com/?bacchus_desktop=1');
      final d = await _pageReport('bacchus_desktop');
      log('desktop on ${line(d)} ua ${d?['ua']}');
      _zoomTo(150);
      await Future<void>.delayed(const Duration(seconds: 1));
      await _browser.load('https://example.com/?bacchus_zoom=1');
      log('zoom set ${line(await _pageReport('bacchus_zoom'))}');
    } on Object catch (e) {
      log('desktop error $e');
    } finally {
      _zoomTo(100);
      if (_desktopNow) await _toggleDesktop();
      if (mounted) setState(() => _zooming = false);
      log('desktop saved after reset ${_prefs.saved().length}');
    }
  }

  /// Smoke test: the audio mixer on a quiet test tone (media.js adds it on
  /// example.com in dev builds). It starts muted, as audible autoplay is
  /// refused; tool/smoke.sh taps the page after BACCHUS_MEDIA_READY to turn
  /// its sound on. The emulator has
  /// no audio device, so Gecko's media session may never start: smoke.sh
  /// treats that part as a warning, and checks the volume the page reports.
  Future<void> _mediaCheck(void Function(String) log) async {
    // The permission dialog would cover the page; not part of this check.
    final asked = _settings.notificationsAsked;
    _settings.notificationsAsked = true;
    final reports = <Map<String, dynamic>>[];
    _browser.onMediaReport = (t, r) {
      if (r['top'] == true) reports.add(r);
    };
    TabState? tab;
    try {
      await _browser.load('https://example.com/?bacchus_media=1');
      tab = _browser.active;
      if (tab == null) {
        log('media no tab');
        return;
      }
      await Future<void>.delayed(const Duration(seconds: 4));
      // ignore: avoid_print
      print('BACCHUS_MEDIA_READY');
      var ports = 0;
      for (var i = 0; i < 60 && ports == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        ports = await _browser.mediaReport(tab.id);
      }
      log('media ports $ports');
      for (var i = 0; i < 10 && !tab.mediaActive; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      log('media session active=${tab.mediaActive} playing=${tab.playing}');
      if (ports == 0) return;
      Future<Map<String, dynamic>?> report() async {
        reports.clear();
        await _browser.mediaReport(tab!.id);
        for (var i = 0; i < 10 && reports.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        return reports.isEmpty ? null : reports.last;
      }

      String line(Map<String, dynamic>? r) => r == null
          ? 'no report'
          : 'count=${r['count']} playing=${r['playing']} '
                'mixer=${r['mixer']} volumes=${(r['volumes'] as List?)?.join(',')}';
      log('media start ${line(await report())}');
      await _browser.setVolume(tab.id, 30);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      log('media volume30 ${line(await report())}');
      await _browser.setVolume(tab.id, 100);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      log('media volume100 ${line(await report())}');
      await _browser.setMuted(tab.id, true);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      log('media muted ${tab.muted} ${line(await report())}');
      await _browser.setMuted(tab.id, false);
      await _browser.mediaControl(tab.id, 'pause');
      await Future<void>.delayed(const Duration(seconds: 1));
      log(
        'media paused ${line(await report())} session_playing=${tab.playing}',
      );
    } on Object catch (e) {
      log('media error $e');
    } finally {
      _browser.onMediaReport = null;
      _settings.notificationsAsked = asked;
      final t = tab;
      if (t != null) {
        await _browser.setVolume(t.id, 100).catchError((Object _) {});
        await _browser.setMuted(t.id, false).catchError((Object _) {});
      }
      log('media done');
    }
  }

  /// Smoke test: reader view on a real article (Wikipedia): the page is
  /// found to be an article, reader view shows it with its title and text,
  /// takes a new style, and closes again.
  Future<void> _readerCheck(void Function(String) log) async {
    try {
      await _browser.load('https://en.m.wikipedia.org/wiki/Dionysus');
      final t = _browser.active;
      if (t == null) {
        log('reader no tab');
        return;
      }
      // The tab's previous page may have been readerable too: wait for the
      // article itself.
      bool ready() => t.readerable && t.url.contains('wikipedia.org/wiki/');
      for (var i = 0; i < 60 && !ready(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      log('reader readerable ${ready()} url ${t.url}');
      if (!ready()) return;
      final got = <Map<String, dynamic>>[];
      final before = _browser.onReader;
      _browser.onReader = (tab) {
        before?.call(tab);
        if (tab.id == t.id) {
          got.add({'on': tab.readerOn, 'error': tab.readerError});
        }
      };
      try {
        final sent = await _browser.readerShow(t.id, {
          'font': 'serif',
          'size': 20,
          'width': 'medium',
          'theme': 'sepia',
        });
        for (var i = 0; i < 20 && !t.readerOn && t.readerError.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        log('reader shown sent=$sent on=${t.readerOn} error=${t.readerError}');
        final r = await _pageReader(t);
        log('reader page $r');
        await _browser.readerStyle(t.id, {'theme': 'dark', 'size': 24});
        await _browser.readerHide(t.id);
        for (var i = 0; i < 20 && t.readerOn; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        log('reader closed on=${t.readerOn} events=${got.length}');
      } finally {
        _browser.onReader = before;
      }
    } on Object catch (e) {
      log('reader error $e');
    }
  }

  /// Smoke test: on-device translation of a German Wikipedia page into
  /// English. The emulator may lack the CPU features the translator needs,
  /// and the first run downloads the models, so smoke.sh only requires the
  /// language list; the translation itself is a warning when it doesn't
  /// show in time. Downloaded models are deleted afterwards.
  Future<void> _translateCheck(void Function(String) log) async {
    try {
      final info = await _browser.translateInfo();
      log(
        'translate supported ${info.supported} from ${info.from.length} '
        'to ${info.to.length} preferred ${info.preferred.join(',')} '
        'error ${info.error.isEmpty ? '-' : info.error}',
      );
      if (!info.supported) return;
      // Every language report Gecko sends while the page loads, with the
      // address at the time.
      final seen = <String>[];
      final before = _browser.onEvent;
      _browser.onEvent = (method, value) {
        before?.call(method, value);
        if (method == 'onTranslate' && value is Map) {
          final a = _browser.active;
          seen.add(
            '${value['docLang'] ?? (value['expected'] == true
                    ? 'expected'
                    : value['offer'] == true
                    ? 'offer'
                    : '-')}'
            '@${a == null ? '?' : Uri.tryParse(a.url)?.host ?? a.url}',
          );
        }
      };
      try {
        await _browser.load('https://de.wikipedia.org/wiki/Dionysos');
        await _translateRun(log);
      } finally {
        _browser.onEvent = before;
        log('translate events ${seen.join(' ')}');
      }
    } on Object catch (e) {
      log('translate error $e');
    }
  }

  Future<void> _translateRun(void Function(String) log) async {
    try {
      final t = _browser.active;
      if (t == null) return;
      // The tab's previous page has a language too: wait for this one.
      bool ready() =>
          t.url.contains('de.wikipedia.org') && t.translateDocLang == 'de';
      for (var i = 0; i < 60 && !ready(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      log(
        'translate page doc=${t.translateDocLang} user=${t.translateUserLang} '
        'expected=${t.translateExpected} supported=${t.translateSupported}',
      );
      final size = await _browser.translateDownloadSize('de', 'en');
      log('translate download $size');
      try {
        await _browser.translatePage(t.id, 'de', 'en');
        log('translate asked');
      } on Object catch (e) {
        log('translate ask failed $e');
      }
      for (
        var i = 0;
        i < 240 && !t.translateVisible && t.translateError.isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      log(
        'translate visible=${t.translateVisible} ready=${t.translateEngineReady} '
        'to=${t.translateTo} error=${t.translateError.isEmpty ? '-' : t.translateError}',
      );
      await _browser.translateRestore(t.id).catchError((Object _) {});
      for (var i = 0; i < 20 && t.translated; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      log('translate restored=${!t.translated}');
      await _browser.translateModel(null, download: false);
      final left = (await _browser.translateModels()).where(
        (m) => m.downloaded,
      );
      log('translate models left ${left.length}');
    } on Object catch (e) {
      log('translate error $e');
    }
  }

  /// Smoke test: tab card previews and the private look. A preview of a
  /// real page is a JPEG of a few kB; a private tab in front blocks
  /// screenshots, and a normal one does not.
  Future<void> _lookCheck(void Function(String) log) async {
    try {
      final t = _browser.active;
      if (t == null) return;
      await _browser.load('https://example.com/?bacchus_look=1');
      for (
        var i = 0;
        i < 40 && (t.loading || !t.url.contains('bacchus_look'));
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      // Let the page paint.
      await Future<void>.delayed(const Duration(seconds: 1));
      await _browser.capturePreview();
      final shot = _browser.preview(t.id);
      final jpeg =
          shot != null && shot.length > 3 && shot[0] == 0xFF && shot[1] == 0xD8;
      log('look preview bytes=${shot?.length ?? 0} jpeg=$jpeg');
      final normalSecure = await Auth.isSecure();
      await _browser.newTab(
        private: true,
        url: 'https://example.com/?bacchus_look_private=1',
      );
      await Future<void>.delayed(const Duration(milliseconds: 800));
      final privateSecure = await Auth.isSecure();
      final p = _browser.active;
      if (p != null && p.private) await _browser.closeTab(p.id);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      final afterSecure = await Auth.isSecure();
      log(
        'look secure normal=$normalSecure private=$privateSecure '
        'after=$afterSecure',
      );
    } on Object catch (e) {
      log('look error $e');
    }
  }

  /// Smoke test: the built-in keyboard types into a page. The page's input
  /// has focus on load and copies what it gets into the title.
  Future<void> _typingCheck(void Function(String) log) async {
    try {
      final t = _browser.active;
      if (t == null) return;
      await _browser.load(
        'data:text/html,<title>typing</title><input id=q autofocus '
        'oninput="document.title=\'typed:\'%2Bthis.value">',
      );
      for (var i = 0; i < 40 && (t.loading || t.label != 'typing'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      await Future<void>.delayed(const Duration(seconds: 1));
      final ok = await _browser.kbCommit('bacchus');
      for (var i = 0; i < 20 && !t.label.startsWith('typed:'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      log('typing commit=$ok title=${t.label}');
      // Backspace swipe on a page: add a word, select it back, delete it.
      await _browser.kbCommit(' two');
      for (var i = 0; i < 20 && t.label != 'typed:bacchus two'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      final before = await _browser.kbBefore();
      final sel = await _browser.kbSelectBack(wordsBack(before, 1));
      await _browser.kbDelete();
      // The page's title drops the trailing space.
      for (var i = 0; i < 20 && t.label != 'typed:bacchus'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      log('sweep before="$before" select=$sel title="${t.label}"');
    } on Object catch (e) {
      log('typing error $e');
    }
    await _iconFontCheck(log);
  }

  /// Icon fonts (Font Awesome from a CDN): logs whether the page could use
  /// the downloaded font, for hael's "icons missing" report.
  Future<void> _iconFontCheck(void Function(String) log) async {
    try {
      final t = _browser.active;
      if (t == null) return;
      await _browser.load(
        'data:text/html,<title>icons</title><link rel=stylesheet '
        'href="https://cdnjs.cloudflare.com/ajax/libs/font-awesome/4.7.0/css/font-awesome.min.css">'
        '<i class="fa fa-reply" style="font-size:40px"></i><script>'
        'const B="https://cdnjs.cloudflare.com/ajax/libs/font-awesome/4.7.0/";'
        'addEventListener("load",async()=>{const r=[];'
        'r.push("sheets="%2Bdocument.styleSheets.length);'
        'try{r.push("rules="%2Bdocument.styleSheets[0].cssRules.length)}catch(e){r.push("rules="%2Be.name)}'
        'r.push("faces="%2B[...document.fonts].map(x=>x.family%2B"/"%2Bx.status).join("|"));'
        'const go=async(n,u,m)=>{try{const c=await fetch(u,{mode:m});r.push(n%2B"="%2B(c.type==="opaque"?"opaque":c.status))}catch(e){r.push(n%2B"=fail")}};'
        'await go("css",B%2B"css/font-awesome.min.css","cors");'
        'await go("cssNoCors",B%2B"css/font-awesome.min.css","no-cors");'
        'await go("github",'
        '"https://api.github.com/zen","cors");'
        'await go("jsdelivr","https://cdn.jsdelivr.net/npm/font-awesome@4.7.0/css/font-awesome.min.css","cors");'
        'try{const f=new FontFace("T","url("%2BB%2B"fonts/fontawesome-webfont.woff2?v=4.7.0)");'
        'await f.load();r.push("face=loaded")}catch(e){r.push("face="%2Be.name%2B":"%2Be.message)}'
        'r.push("check="%2Bdocument.fonts.check("40px FontAwesome"));'
        'document.title="icons:"%2Br.join(" ")})</script>',
      );
      for (var i = 0; i < 60 && !t.label.startsWith('icons:'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      log('iconfont title=${t.label}');
      const css =
          'https://cdnjs.cloudflare.com/ajax/libs/font-awesome/4.7.0/css/font-awesome.min.css';
      // Open the stylesheet as a page: a failure shows Gecko's error
      // category and code in the log (BacchusLoad).
      String? err;
      final before = _browser.onEvent;
      _browser.onEvent = (method, value) {
        before?.call(method, value);
        if (method == 'onLoadError' && value is Map) {
          err = 'category=${value['category']} code=${value['code']}';
        }
      };
      try {
        await _browser.load(css);
        for (
          var i = 0;
          i < 60 && err == null && (t.loading || t.url != css);
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
        await Future<void>.delayed(const Duration(seconds: 2));
      } finally {
        _browser.onEvent = before;
      }
      log(
        'iconfont direct url=${t.url} title=${t.label} error=${err ?? 'none'}',
      );
      const font =
          'https://cdnjs.cloudflare.com/ajax/libs/font-awesome/4.7.0/fonts/fontawesome-webfont.woff2?v=4.7.0';
      for (final (name, url, type) in [
        ('css', css, 'stylesheet'),
        ('font', font, 'font'),
        (
          'jsdelivr',
          'https://cdn.jsdelivr.net/npm/font-awesome@4.7.0/css/font-awesome.min.css',
          'stylesheet',
        ),
      ]) {
        for (final source in ['https://example.com/', 'data:text/html,x']) {
          final d = await _browser
              .shieldsCheck(url, source, type)
              .timeout(const Duration(seconds: 5), onTimeout: () => 'timeout');
          log('iconfont shields $name from ${source.substring(0, 10)}: $d');
        }
      }
    } on Object catch (e) {
      log('iconfont error $e');
    }
  }

  /// The reader state the page reports (title, words), for the smoke test.
  Future<String> _pageReader(TabState t) async {
    final done = Completer<String>();
    final before = _browser.onEvent;
    _browser.onEvent = (method, value) {
      before?.call(method, value);
      if (method == 'onReader' && value is Map && !done.isCompleted) {
        done.complete(
          'title="${value['title']}" words=${value['words']} on=${value['on']}',
        );
      }
    };
    try {
      await _browser.readerState(t.id);
      return await done.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => 'no answer',
      );
    } finally {
      _browser.onEvent = before;
    }
  }

  /// Dev builds started by the emulator smoke test run the self-test by
  /// themselves and print the report to the log (tool/smoke.sh reads it).
  Future<void> _autoSelfTest() async {
    final Map<Object?, Object?>? opts;
    try {
      opts = await const MethodChannel('bacchus/app')
          .invokeMethod<Map<Object?, Object?>>('launchOptions');
    } on Object {
      return;
    }
    if (!mounted) return;
    if (opts?['tabsCheck'] == true) return _tabsRestoreCheck();
    if (opts?['selftest'] != true) return;
    _settings.onboarded = true;
    void done() {
      if (!_selfTest.done) return;
      _selfTest.removeListener(done);
      // One line per log entry: logcat cuts long lines.
      for (final line in _selfTest.report().split('\n')) {
        // ignore: avoid_print
        print('BACCHUS_REPORT $line');
      }
      // ignore: avoid_print
      print('BACCHUS_REPORT_END');
      // Session restore first: YouTube can overload the CI emulator, so
      // it runs last, after the restart (see _tabsRestoreCheck).
      _tabsSaveCheck();
    }

    _selfTest.addListener(done);
    _runSelfTest();
  }

  /// A keyboard was plugged in or out (also Bluetooth).
  void _onPhysicalKeyboard(bool connected) {
    if (connected == _physicalKeyboard) return;
    setState(() => _physicalKeyboard = connected);
    // The address field picked its keyboard when it got focus: give the
    // focus back so the right keyboard (or none) comes up now.
    if (_addressFocus.hasFocus) {
      final typed = _address.value;
      _addressFocus.unfocus();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _address.value = typed;
        _addressFocus.requestFocus();
      });
    }
  }

  Future<void> _syncKeyboard() async {
    try {
      _physicalKeyboard = await _browser.setBuiltInKeyboard(
        _settings.builtInKeyboard,
      );
    } on Object {
      _physicalKeyboard = false;
    }
    if (mounted) setState(() {});
  }

  Future<void> _updateListsIfDue({bool force = false}) async {
    if (!_safety.available || (!force && !_settings.listsDue)) return;
    final n = await _safety.update(
      (url, {headers}) => _browser.fetch(url, headers: headers),
      abuseKey: _settings.abuseChKey,
    );
    if (n > 0) _settings.listsUpdated = DateTime.now();
  }

  Future<bool> _checkLoad(int tab, String url) async {
    final v = _safety.checkUrl(url);
    if (v == null) return true;
    setState(() => _blocked[tab] = (url: url, verdict: v));
    return false;
  }

  // ---- password autofill (vault in the Rust core) ----

  Future<List<Map<String, Object?>>> _loginFetch(String domain) async {
    final v = widget.vault;
    if (v == null || !v.exists) return const [];
    // Never fill in private tabs (PLAN 3.4). The engine doesn't say which
    // tab asks, so nothing is handed out while a private tab is in front;
    // a pick is refused for private tabs on the native side too.
    if (_browser.active?.private ?? false) return const [];
    if (!v.unlocked) {
      _offerUnlock(domain);
      return const [];
    }
    // The engine asks by domain ("example.com"), so logins saved on
    // www. or accounts. are found too; it keeps those that fit the page.
    return [
      for (final l in v.findDomain(domain))
        {
          'id': l.id,
          'origin': l.origin,
          'username': l.username,
          'password': l.password,
        },
    ];
  }

  DateTime? _unlockOffered;
  void _offerUnlock(String domain) {
    final v = widget.vault;
    if (v == null || v.unlocked) return;
    final last = _unlockOffered;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 30)) {
      return;
    }
    _unlockOffered = DateTime.now();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text(
          'The vault is locked. Unlock it to fill saved logins.',
        ),
        action: SnackBarAction(
          label: 'Unlock',
          onPressed: () async {
            if (await unlockVault(context, v)) _browser.reload();
          },
        ),
      ),
    );
  }

  Future<String?> _loginSelect(
    int tab,
    List<Map<String, dynamic>> options,
  ) async {
    if (!mounted || options.isEmpty) return null;
    return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('Fill which login?')),
            for (final o in options)
              ListTile(
                leading: const Icon(Icons.key_outlined),
                title: Text(
                  (o['username'] as String?)?.isNotEmpty == true
                      ? o['username'] as String
                      : '(no username)',
                ),
                onTap: () {
                  widget.vault?.markUsed();
                  Navigator.pop(c, o['guid']?.toString());
                },
              ),
          ],
        ),
      ),
    );
  }

  void _loginSave(int tabId, Map<String, dynamic> login) {
    final v = widget.vault;
    final tab = _browser.tab(tabId);
    if (v == null ||
        tab == null ||
        tab.private ||
        !_settings.offerSavePasswords ||
        !mounted) {
      return;
    }
    final origin = login['origin'] as String? ?? tab.url;
    final site = siteKey(origin);
    if (_settings.neverSave.contains(site)) return;
    final username = login['username'] as String? ?? '';
    final password = login['password'] as String? ?? '';
    if (password.isEmpty) return;
    if (v.unlocked) {
      final same = v
          .find(origin)
          .where((l) => l.username == username)
          .firstOrNull;
      if (same?.password == password) return; // already saved
    }
    final host = Uri.tryParse(origin)?.host ?? origin;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 12),
        content: Text(
          'Save the password for ${username.isEmpty ? host : '$username on $host'}?',
        ),
        action: SnackBarAction(
          label: 'Save',
          onPressed: () async {
            if (!v.exists) {
              await Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => VaultScreen(vault: v)),
              );
            }
            if (!mounted || !await unlockVault(context, v)) return;
            final same = v
                .find(origin)
                .where((l) => l.username == username)
                .firstOrNull;
            if (same != null) {
              v.update(
                same.id,
                origin: origin,
                username: username,
                password: password,
                notes: same.notes,
              );
            } else {
              v.add(origin: origin, username: username, password: password);
            }
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Saved in the vault')),
              );
            }
          },
        ),
      ),
    );
    // "Never for this site" lives in Settings → Passwords.
  }

  void _onDownloadReady(Download d) {
    if (!mounted) return;
    _showDownloads();
  }

  void _showShields() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => ShieldsSheet(
        browser: _browser,
        shields: _shields,
        popupsBlocked: _silentlyBlocked,
        onForgetSite: _forgetSite,
        onOpenUbo: _openUbo,
      ),
    );
    _shields.refreshStatus().catchError((_) {});
  }

  /// Switches between Bacchus Shields and the bundled uBlock Origin. The
  /// choice is saved only when the switch worked; returns the error if not.
  Future<String?> _setBlockingEngine(String engine, {bool save = true}) async {
    try {
      final r = await _browser.setBlockingEngine(engine);
      if (save && r.error == null) _settings.blockingEngine = r.engine;
      await _shields.refreshStatus();
      return r.error;
    } on Object catch (e) {
      return '$e';
    }
  }

  Future<void> _openUbo() async {
    final url = await _browser.uboDashboard();
    if (url == null) return;
    await _browser.newTab(url: url);
  }

  Future<void> _forgetSite(String url) async {
    final host = Uri.tryParse(url)?.host ?? '';
    if (host.isEmpty) return;
    try {
      await _browser.forgetSite(host);
      final store = _store;
      if (store != null) {
        for (final v in store.history(search: host, limit: 100000)) {
          if (Uri.tryParse(v.url)?.host == host) store.deleteVisit(v.id);
        }
      }
      _policy.forget(url);
      _prefs.forget(url);
      await _shields.forget(url);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$host forgotten')));
      }
      await _browser.reload();
    } on Object catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not forget: $e')));
      }
    }
  }

  /// "Delete everything" (docs/PLAN.md 3.5).
  Future<void> _burn() async {
    var vault = false, bookmarks = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          icon: const Icon(Icons.local_fire_department),
          title: const Text('Burn everything?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Closes all tabs and deletes history, saved searches, cookies, site data, '
                'cache, downloads and per-site settings. Your app settings stay.',
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: bookmarks,
                onChanged: (v) => set(() => bookmarks = v ?? false),
                title: const Text('Also delete bookmarks'),
              ),
              if (widget.vault?.exists ?? false)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: vault,
                  onChanged: (v) => set(() => vault = v ?? false),
                  title: const Text('Also delete the password vault'),
                  subtitle: const Text(
                    'Cannot be undone. Export it first if you need it.',
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Burn'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final problems = await _burnNow(bookmarks: bookmarks, vault: vault);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          problems.isEmpty
              ? 'Everything burned.'
              : 'Burned, with problems: ${problems.join('; ')}',
        ),
      ),
    );
    setState(() {});
  }

  /// Closes every tab and deletes web data, history, saved and closed tabs,
  /// site settings and downloads (plus bookmarks and the vault if asked).
  /// App settings stay. Returns what went wrong, if anything.
  Future<List<String>> _burnNow({
    required bool bookmarks,
    required bool vault,
  }) async {
    final problems = <String>[];
    Future<void> step(String name, FutureOr<void> Function() f) async {
      try {
        await f();
      } on Object catch (e) {
        problems.add('$name: $e');
      }
    }

    await step('engine', _browser.burn);
    // Burn closes tabs without them counting as "recently closed".
    await step('tabs', _session.clear);
    await step('blocked count', _blockedToday.clear);
    final store = _store;
    if (store != null) {
      await step('history', store.clearHistory);
      await step('site settings', store.clearSites);
      await step('zoom and desktop sites', _prefs.clearAll);
      if (bookmarks) await step('bookmarks', store.clearBookmarks);
    }
    if (vault && widget.vault != null) {
      await step('vault', widget.vault!.wipe);
      await step('fingerprint key', Auth.forgetVaultKey);
    }
    _policy.clear();
    await step('shields', _shields.clearAll);
    await step('downloads', _downloads.clearAll);
    await step(
      'clipboard',
      () => Clipboard.setData(const ClipboardData(text: '')),
    );
    _blocked.clear();
    _silentlyBlocked = 0;
    await _ensureTab();
    return problems;
  }

  void _showDownloads() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => DownloadsSheet(
        downloads: _downloads,
        virusTotalOn: _settings.virusTotal,
      ),
    );
  }

  /// There is always at least one tab; closing the last opens a fresh one.
  Future<void> _ensureTab() async {
    if (_browser.tabs.isNotEmpty || _openingTab) return;
    _openingTab = true;
    try {
      await _browser.newTab(url: _newTabUrl);
    } on Object {
      // No engine (tests on the host): stay empty.
    } finally {
      _openingTab = false;
    }
  }

  /// The tab whose address the bar shows, to notice tab switches.
  int? _addressTab;

  void _onBackgrounds() {
    if (mounted) setState(() {});
  }

  void _onBrowserChanged() {
    final shown = displayUrl(_browser.url, query: _browser.active?.query);
    final id = _browser.active?.id;
    if (id != _addressTab) {
      // Another tab (new, switched, or after Burn): never keep text typed
      // for the previous one.
      _addressTab = id;
      if (_finding) _closeFind();
      _zooming = false;
      _address.text = shown;
      if (_addressFocus.hasFocus) {
        _address.selection = TextSelection(
          baseOffset: 0,
          extentOffset: shown.length,
        );
      }
    } else if (!_addressFocus.hasFocus && _address.text != shown) {
      _address.text = shown;
    }
    if (_browser.tabs.isEmpty) _ensureTab();
    // A private tab in front is kept out of screenshots and the recent
    // apps preview.
    Auth.setSecure(_browser.active?.private ?? false, reason: 'private');
    _blocked.removeWhere((id, _) => _browser.tab(id) == null);
    if (!_browser.tabs.any((t) => t.private)) {
      _downloads.discardPrivate();
      _prefs.clearPrivate();
    }
    setState(() {});
  }

  void _recordVisit(TabState t) {
    final store = _store;
    if (store == null ||
        t.private ||
        _selfTest.running ||
        !_settings.saveHistory) {
      return;
    }
    final uri = Uri.tryParse(t.url);
    if (uri == null || !(uri.scheme == 'https' || uri.scheme == 'http')) return;
    try {
      store.visit(
        t.url,
        t.title,
        query: _settings.saveQueries ? t.query : null,
      );
    } on Object {
      // History is best effort; browsing goes on.
    }
  }

  void _openPopup(PopupRequest req) {
    if (req.target.isEmpty) return;
    final opener = _browser.tab(req.tab);
    _browser.newTab(url: req.target, private: opener?.private ?? false);
  }

  void _onPopup(PopupRequest req) {
    if (_selfTest.running) {
      _selfTest.popupBlocked(req);
      return;
    }
    switch (_policy.ruleFor(req.opener)) {
      case SitePopupRule.allow:
        _openPopup(req);
      case SitePopupRule.block:
        setState(() => _silentlyBlocked++);
      case SitePopupRule.ask:
        setState(() {
          _pendingCount = _pending != null && _pending!.opener == req.opener
              ? _pendingCount + 1
              : 1;
          _pending = req;
        });
        // Ignored chips count as Deny.
        _chipTimer?.cancel();
        _chipTimer = Timer(
          const Duration(seconds: 8),
          () => _choose(PopupChoice.deny),
        );
    }
  }

  void _choose(PopupChoice choice) {
    final req = _pending;
    _chipTimer?.cancel();
    if (req == null) return;
    if (_policy.apply(req.opener, choice)) _openPopup(req);
    setState(() => _pending = null);
  }

  /// Self-test checks for the app's own storage and settings.
  Future<List<SelfTestResult>> _appChecks() async {
    SelfTestResult r(
      String id,
      String name,
      bool ok,
      String detail, {
      bool info = false,
    }) => SelfTestResult(
      'App storage',
      id,
      name,
      info ? TestStatus.info : (ok ? TestStatus.pass : TestStatus.fail),
      detail,
    );
    final store = _store;
    final out = <SelfTestResult>[
      r(
        'store_open',
        'Encrypted store opened',
        store != null,
        store != null
            ? 'key from Android Keystore'
            : 'not available: nothing is saved',
      ),
    ];
    if (store != null) {
      try {
        const k = 'selftest_probe';
        final v = DateTime.now().microsecondsSinceEpoch.toString();
        store.setSetting(k, v);
        final back = store.settings()[k];
        store.setSetting(k, null);
        out.add(
          r(
            'store_rw',
            'Store write and read back',
            back == v,
            back == v ? 'ok' : 'got $back',
          ),
        );
      } on Object catch (e) {
        out.add(r('store_rw', 'Store write and read back', false, '$e'));
      }
      try {
        _session.flush();
        final saved = store.tabs();
        final private = {
          for (final t in _browser.tabs)
            if (t.private && t.url.startsWith('http')) t.url,
        };
        final leaked = [
          ...saved.open,
          ...saved.closed,
        ].where((t) => private.contains(t.url)).length;
        out.add(
          r(
            'session_no_private',
            'Private tabs never saved',
            leaked == 0,
            leaked == 0
                ? '${private.length} private tab(s) open, none in the saved session'
                : '$leaked private tab(s) found in the saved session',
          ),
        );
        out.add(
          r(
            'session',
            'Session restore',
            true,
            'restore ${_settings.restoreTabs}, burn on exit ${_settings.burnOnExit}, '
                '${saved.open.length} saved, ${saved.closed.length} recently closed '
                '(kept after restart ${_settings.keepClosedTabs})',
            info: true,
          ),
        );
      } on Object catch (e) {
        out.add(r('session', 'Session restore', false, '$e'));
      }
      try {
        final sw = Stopwatch()..start();
        final n = store.suggest('a', limit: 5).length;
        store.complete('a');
        sw.stop();
        out.add(
          r(
            'suggest_local',
            'Address suggestions ranked on the phone',
            true,
            '$n match(es) for "a" in ${sw.elapsedMilliseconds} ms from the encrypted store, '
                'no network; ${_settings.suggestionCount} shown, inline ${_settings.inlineComplete}',
          ),
        );
        out.add(
          r(
            'new_tab',
            'New tab page',
            true,
            'on ${_settings.newTabPage}, ${store.topSites().length} tile(s), '
                '${_blockedToday.count} blocked today',
            info: true,
          ),
        );
      } on Object catch (e) {
        out.add(
          r(
            'suggest_local',
            'Address suggestions ranked on the phone',
            false,
            '$e',
          ),
        );
      }
    }
    // Copy clean address: the same tags Shields strips from loads.
    {
      const tagged =
          'https://shop.example/item?id=7&utm_source=news&fbclid=abc&gclid=x#top';
      const yt = 'https://www.youtube.com/watch?v=abc&si=track&feature=share';
      const other = 'https://maps.example/?si=1&feature=roads';
      final a = cleanUrl(tagged);
      final b = cleanUrl(yt);
      final c = cleanUrl(other);
      final ok =
          a == 'https://shop.example/item?id=7#top' &&
          b == 'https://www.youtube.com/watch?v=abc' &&
          c == other;
      out.add(
        SelfTestResult(
          'Tracking',
          'copy_clean',
          'Copied and shared links lose tracking tags',
          ok ? TestStatus.pass : TestStatus.fail,
          ok
              ? 'utm_*, fbclid, gclid and ${stripParams.length - 2} more removed; '
                    'YouTube/Spotify si and feature removed only on those sites'
              : 'got $a | $b | $c',
        ),
      );
    }
    // Zoom and desktop site in a private tab: used, never saved.
    {
      const probe = 'https://zoom.bacchus-selftest.example/page';
      _prefs.setZoom(probe, 150, private: true);
      _prefs.setDesktop(probe, true, private: true);
      Map<String, dynamic> stored = const {};
      try {
        stored = store?.site('https://bacchus-selftest.example') ?? const {};
      } on Object {
        stored = const {};
      }
      final used =
          _prefs.zoomFor(probe, private: true) == 150 &&
          _prefs.desktopFor(probe, private: true);
      final notNormal = _prefs.zoomFor(probe, private: false) == 100;
      final ok =
          used &&
          notNormal &&
          stored['zoom'] == null &&
          stored['desktop'] == null;
      _prefs.forget(probe);
      out.add(
        r(
          'site_prefs_private',
          'Private tabs never save zoom or desktop site',
          ok,
          ok
              ? 'used in private tabs only, nothing in the store; '
                    '${_prefs.saved().length} site(s) saved from normal tabs, '
                    'always desktop ${_settings.alwaysDesktop}'
              : 'used $used, normal unaffected $notNormal, stored $stored',
        ),
      );
    }
    out.add(
      r(
        'search',
        'Search settings',
        true,
        '${_settings.searchEngine.label}, POST ${_settings.startpagePost}, '
            'history ${_settings.saveHistory} (${_settings.historyDays}d), queries ${_settings.saveQueries}',
        info: true,
      ),
    );
    final c = _safety.counts;
    final updated =
        'updated ${_settings.listsUpdated?.toIso8601String() ?? 'never'}';
    String err(String list) => _safety.lastError[list] == null
        ? ''
        : '; error: ${_safety.lastError[list]}';
    // Every list must have entries: an empty one protects against nothing.
    SelfTestResult list(String id, String name, int n, String what) =>
        SelfTestResult(
          'Safety lists',
          id,
          name,
          _safety.available && n > 0 ? TestStatus.pass : TestStatus.fail,
          !_safety.available
              ? 'lists not available'
              : '$n $what; $updated${err(id.substring(5))}',
        );
    out
      ..add(
        list(
          'list_urlhaus',
          'Malware list (URLhaus) loaded',
          (c['malware_hosts'] ?? 0) + (c['malware_urls'] ?? 0),
          'malware domains and URLs',
        ),
      )
      ..add(
        list(
          'list_phishing',
          'Phishing list (Phishing Army) loaded',
          c['phishing_hosts'] ?? 0,
          'phishing domains',
        ),
      );
    final hashes = c['malware_hashes'] ?? 0;
    final skip = _safety.skipped['malwarebazaar'];
    out.add(
      skip != null && hashes == 0
          ? SelfTestResult(
              'Safety lists',
              'list_malwarebazaar',
              'Malware file hashes (MalwareBazaar)',
              TestStatus.info,
              'off: $skip (Settings → Safety)',
            )
          : list(
              'list_malwarebazaar',
              'Malware file hashes (MalwareBazaar) loaded',
              hashes,
              'hashes',
            ),
    );
    final vault = widget.vault;
    if (vault != null) {
      try {
        final t = Map<String, dynamic>.from(
          NativeCore.load().call('vault.selftest') as Map,
        );
        for (final k in [
          'encrypted',
          'round_trip',
          'wrong_password_rejected',
          'tamper_rejected',
          'pin_hash',
        ]) {
          out.add(
            SelfTestResult(
              'Vault',
              'vault_$k',
              'Vault crypto: ${k.replaceAll('_', ' ')}',
              t[k] == true ? TestStatus.pass : TestStatus.fail,
              '${t[k]}',
            ),
          );
        }
        out.add(
          SelfTestResult(
            'Vault',
            'vault_kdf',
            'Vault key derivation',
            TestStatus.info,
            '${t['kdf_default']}',
          ),
        );
      } on Object catch (e) {
        out.add(
          SelfTestResult(
            'Vault',
            'vault_selftest',
            'Vault crypto checks',
            TestStatus.fail,
            '$e',
          ),
        );
      }
      out.add(
        SelfTestResult(
          'Vault',
          'vault_state',
          'Vault',
          TestStatus.info,
          vault.exists
              ? '${vault.unlocked ? 'unlocked' : 'locked'}, ${vault.count} logins'
              : 'not created',
        ),
      );
    }
    final lk = widget.lock;
    if (lk != null) {
      out.add(
        SelfTestResult(
          'Vault',
          'app_lock',
          'App lock on',
          lk.enabled ? TestStatus.pass : TestStatus.fail,
          lk.enabled
              ? 'PIN${_settings.appLockFingerprint ? ' + fingerprint' : ''}, after ${_settings.appLockAfter.inSeconds}s'
              : 'off',
        ),
      );
    }
    final sh = _shields;
    out.add(
      SelfTestResult(
        'Shields',
        'engine',
        'Ad and tracker blocking engine running',
        sh.ready && sh.rules > 1000 ? TestStatus.pass : TestStatus.fail,
        sh.ready
            ? '${sh.rules} rules, lists ${sh.source}, updated ${sh.updated?.toIso8601String() ?? '?'}'
                  '${sh.errors.isEmpty ? '' : '; errors ${sh.errors}'}'
            : 'not ready: ${sh.status.isEmpty ? 'no status from the extension' : sh.status}',
      ),
    );
    try {
      final info = await _browser.deviceInfo();
      final bundled = info['ubo_bundled'] == true;
      out.add(
        SelfTestResult(
          'Shields',
          'ubo_bundled',
          'uBlock Origin engine bundled (Settings, Shields, Blocking engine)',
          bundled ? TestStatus.pass : TestStatus.fail,
          bundled
              ? 'engine ${sh.engine}, uBO ${info['ubo_enabled'] == true ? 'on' : 'off'}'
                    '${(info['ubo_error'] as String? ?? '').isEmpty ? '' : ', ${info['ubo_error']}'}'
              : 'assets/ubo missing from this build',
        ),
      );
    } on Object catch (e) {
      out.add(
        SelfTestResult(
          'Shields',
          'ubo_bundled',
          'uBlock Origin engine bundled',
          TestStatus.fail,
          '$e',
        ),
      );
    }
    final scriptlets = (sh.status['scriptlets'] as num?)?.toInt() ?? 0;
    out.add(
      SelfTestResult(
        'Shields',
        'scriptlets',
        'uBO scriptlets loaded (YouTube and anti-adblock fixes)',
        scriptlets > 100 ? TestStatus.pass : TestStatus.fail,
        '$scriptlets scriptlets',
      ),
    );
    out.add(
      SelfTestResult(
        'Shields',
        'sites_off',
        'Sites with shields off',
        TestStatus.info,
        sh.sitesWithShieldsOff.isEmpty
            ? 'none'
            : sh.sitesWithShieldsOff.join(', '),
      ),
    );
    out.add(
      SelfTestResult(
        'Shields',
        'rfp_exempt',
        'Sites with relaxed fingerprinting',
        TestStatus.info,
        sh.rfpAtStart.isEmpty ? 'none' : sh.rfpAtStart.join(', '),
      ),
    );
    out.add(
      SelfTestResult(
        'Safety lists',
        'vt',
        'VirusTotal hash lookup',
        TestStatus.info,
        _settings.virusTotal ? 'on (hash only)' : 'off',
      ),
    );
    out.add(
      r(
        'popup_rules',
        'Remembered popup rules',
        true,
        '${_policy.rules.length}',
        info: true,
      ),
    );
    try {
      final n = await _browser.mediaNotice(
        private: true,
        title: 'Secret page title',
        site: 'example.com',
      );
      final shown = n.values.join(' ');
      final leaks = shown.contains('Secret') || shown.contains('example.com');
      out.add(
        SelfTestResult(
          'Private tabs',
          'media_private',
          'Media notification hides what a private tab plays',
          !leaks && n['title'] == 'Private tab'
              ? TestStatus.pass
              : TestStatus.fail,
          'shows "${n['title']}", "${n['text']}"; locked: "${n['lockScreen']}"',
        ),
      );
    } on Object catch (e) {
      out.add(
        SelfTestResult(
          'Private tabs',
          'media_private',
          'Media notification hides what a private tab plays',
          TestStatus.fail,
          '$e',
        ),
      );
    }
    try {
      final info = await _browser.translateInfo();
      final models = info.supported
          ? (await _browser.translateModels()).where((m) => m.downloaded)
          : const <TranslateModel>[];
      out.add(
        SelfTestResult(
          'Translation',
          'translate',
          'On-device translation',
          TestStatus.info,
          info.supported
              ? '${info.from.length} languages; downloaded: '
                    '${models.isEmpty ? 'none' : models.map((m) => m.name).join(', ')}'
              : 'not supported on this phone${info.error.isEmpty ? '' : ' (${info.error})'}',
        ),
      );
    } on Object catch (e) {
      out.add(
        SelfTestResult(
          'Translation',
          'translate',
          'On-device translation',
          TestStatus.info,
          '$e',
        ),
      );
    }
    final tabs = _browser.tabs;
    out.add(
      r(
        'tabs',
        'Open tabs',
        true,
        '${tabs.where((t) => !t.private).length} normal, ${tabs.where((t) => t.private).length} private',
        info: true,
      ),
    );
    return out;
  }

  void _runSelfTest() => _selfTest.start();

  void _onSelfTest() {
    if (!_selfTest.done || !mounted) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => SelfTestSheet(
        run: _selfTest,
        onOpen: _browser.load,
        onRerun: _runSelfTest,
      ),
    );
  }

  void _search(String query, {int? tab}) =>
      _browser.load(_settings.searchFor(query), tab: tab, query: query);

  void _submit(String text) {
    _addressFocus.unfocus();
    if (text.trim().isEmpty) {
      _browser.load(_settings.homeUrl);
      return;
    }
    switch (classifyInput(text)) {
      case GoTo(:final url):
        _browser.load(url);
      case Search(:final query):
        _search(query);
    }
  }

  void _open(String url, String? query) {
    if (query != null) {
      _search(query);
    } else {
      _browser.load(url);
    }
  }

  void _newTab({required bool private}) {
    _browser.newTab(url: _newTabUrl, private: private);
  }

  Bookmark? _currentBookmark() {
    final t = _browser.active;
    if (t == null || _store == null) return null;
    try {
      return _store!
          .bookmarks()
          .where((b) => b.url == t.url && b.query == t.query)
          .firstOrNull;
    } on Object {
      return null;
    }
  }

  void _toggleBookmark() {
    final t = _browser.active;
    final store = _store;
    if (t == null || store == null) return;
    final existing = _currentBookmark();
    try {
      if (existing != null) {
        store.removeBookmark(existing.id);
      } else {
        store.addBookmark(
          t.url,
          t.query != null ? 'Search: ${t.query}' : t.title,
          query: t.query,
        );
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(existing != null ? 'Bookmark removed' : 'Bookmarked'),
        ),
      );
    } on Object catch (e) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Bookmark failed: $e')));
    }
    setState(() {});
  }

  void _push(Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  void _onMenu(_Menu m) {
    switch (m) {
      case _Menu.forward:
        _browser.forward();
      case _Menu.reload:
        _browser.loading ? _browser.stop() : _browser.reload();
      case _Menu.newTab:
        _newTab(private: false);
      case _Menu.newPrivate:
        _newTab(private: true);
      case _Menu.bookmark:
        _toggleBookmark();
      case _Menu.bookmarks:
        _push(BookmarksScreen(store: _store, onOpen: _open));
      case _Menu.history:
        _push(HistoryScreen(store: _store, onOpen: _open));
      case _Menu.downloads:
        _showDownloads();
      case _Menu.darkMode:
        _settings.darkPages = !_settings.darkPages;
        _shields.pushDark();
      case _Menu.burn:
        _burn();
      case _Menu.passwords:
        final v = widget.vault;
        if (v != null) _push(VaultScreen(vault: v));
      case _Menu.settings:
        _push(
          SettingsScreen(
            settings: _settings,
            popups: _policy,
            safety: _safety,
            onUpdateLists: () => _updateListsIfDue(force: true),
            lock: widget.lock,
            onDarkChanged: _shields.pushDark,
            onKeyboardChanged: _syncKeyboard,
            onSelfTest: _selfTest.running ? null : _runSelfTest,
            onBlockingEngine: _setBlockingEngine,
            onBurnOnExitChanged: _syncBurnOnExit,
            sitePrefs: _prefs,
            canDrawOverlays: _browser.canDrawOverlays,
            onTranslation: () =>
                _push(TranslationSettingsScreen(browser: _browser)),
            askOverlay: _browser.askOverlay,
            backgrounds: _backgrounds,
          ),
        );
      case _Menu.selfTest:
        _runSelfTest();
      case _Menu.find:
        _openFind();
      case _Menu.copyAddress:
        _copy(_browser.url);
      case _Menu.savePdf:
        _savePdf();
      case _Menu.print:
        _printPage();
      case _Menu.viewSource:
        _viewSource();
      case _Menu.desktop:
        _toggleDesktop();
      case _Menu.zoom:
        setState(() => _zooming = true);
      case _Menu.mixer:
        _showMixer();
      case _Menu.reader:
        _toggleReader();
      case _Menu.translate:
        _showTranslate();
    }
  }

  Future<void> _showTabs() async {
    // The tab in front gets a fresh preview for the cards.
    if (_settings.tabView == 'cards') await _browser.capturePreview();
    if (!mounted) return;
    final brightness = Theme.of(context).brightness;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => TabsSheet(
        browser: _browser,
        onNewTab: _newTab,
        session: _session,
        cards: _settings.tabView == 'cards',
        privateLook: ThemeData(
          colorSchemeSeed: Color(_settings.privateAccent),
          brightness: brightness,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _backgrounds.removeListener(_onBackgrounds);
    _backgrounds.dispose();
    WidgetsBinding.instance.removeObserver(_lifecycle);
    _session.flush();
    _session.dispose();
    _suggest.removeListener(_onSuggest);
    _suggest.dispose();
    _settings.removeListener(_syncPullDistance);
    _settings.removeListener(_syncAudio);
    _settings.removeListener(_syncReader);
    _prefs.removeListener(_onPrefs);
    _prefs.dispose();
    _findText.dispose();
    _findFocus.dispose();
    _blockedToday.dispose();
    _chipTimer?.cancel();
    _selfTest.dispose();
    _browser.removeListener(_onBrowserChanged);
    if (widget.controller == null) _browser.dispose();
    _downloads.dispose();
    _shields.dispose();
    _settings.dispose();
    _address.dispose();
    _addressFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pending = _pending;
    final private = _browser.active?.private ?? false;
    final blocked = _blocked[_browser.active?.id];
    final toolbar = _Toolbar(
      browser: _browser,
      address: _address,
      focus: _addressFocus,
      private: private,
      blockedCount: (_browser.active?.blocked ?? 0) + _silentlyBlocked,
      onShields: _showShields,
      tabCount: _browser.tabs.length,
      bookmarked: _currentBookmark() != null,
      canBookmark: _canBookmark,
      hint: 'Search ${_settings.searchEngine.label} or type an address',
      onSubmit: _submit,
      onTabs: _showTabs,
      onMenu: _onMenu,
      hasVault: widget.vault != null,
      darkPages: _settings.darkPages,
      builtInKeyboard: _builtInKeyboard,
      selfTestRunning: _selfTest.running,
      desktop: _desktopNow,
      zoom: _zoomNow,
      webPage: _browser.url.startsWith('http'),
      readerable: _browser.active?.readerable ?? false,
      readerOn: _browser.active?.readerOn ?? false,
      onReader: _toggleReader,
      translateShown: _translateShown,
      translated: _browser.active?.translated ?? false,
      onTranslate: _showTranslate,
    );
    // A private tab colours the status bar too: the scaffold shows through
    // above the safe area.
    final privateLook = private
        ? privateThemeFor(_settings.privateAccent)
        : null;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final overlay = private
        ? SystemUiOverlayStyle.light.copyWith(
            statusBarColor: privateBarColor(privateLook!),
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
          )
        : (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
              .copyWith(statusBarColor: Colors.transparent);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onSystemBack();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: overlay,
        child: _scaffold(
          context,
          private,
          privateLook,
          toolbar,
          pending,
          blocked,
        ),
      ),
    );
  }

  Widget _scaffold(
    BuildContext context,
    bool private,
    ThemeData? privateLook,
    Widget toolbar,
    PopupRequest? pending,
    ({String url, Verdict verdict})? blocked,
  ) {
    return Scaffold(
      backgroundColor: private ? privateBarColor(privateLook!) : null,
      body: SafeArea(
        child: Column(
          children: [
            if (private)
              Theme(
                data: privateLook!,
                child: ColoredBox(
                  color: privateBarColor(privateLook),
                  child: toolbar,
                ),
              )
            else
              toolbar,
            if (_browser.loading)
              LinearProgressIndicator(
                value: _browser.progress / 100,
                minHeight: 2,
              ),
            if (_finding)
              _FindBar(
                controller: _findText,
                focus: _findFocus,
                result: _found,
                onChanged: (_) => _find(),
                onNext: () => _find(),
                onPrevious: () => _find(backwards: true),
                onClose: _closeFind,
              ),
            if (_zooming && _browser.url.startsWith('http'))
              _ZoomBar(
                percent: _zoomNow,
                saved: !(_browser.active?.private ?? false),
                onIn: () => _zoomStep(zoomIn: true),
                onOut: () => _zoomStep(zoomIn: false),
                onReset: () => _zoomTo(100),
                onClose: () => setState(() => _zooming = false),
              ),
            Expanded(
              child: Stack(
                children: [
                  const Positioned.fill(child: _GeckoView()),
                  if (_browser.active case final t?
                      when t.blank && !t.loading && blocked == null)
                    Positioned.fill(
                      child: NewTabPage(
                        key: ValueKey('ntp-${t.id}'),
                        backgroundPath: _backgrounds.forTab(private: t.private),
                        backgroundVersion: _settings.backgroundVersion,
                        dim: _settings.backgroundDim,
                        store: _store,
                        private: t.private,
                        blocked: _blockedToday,
                        searchHint:
                            'Search ${_settings.searchEngine.label} or type an address',
                        onSearch: () {
                          _addressFocus.requestFocus();
                          _address.selection = TextSelection(
                            baseOffset: 0,
                            extentOffset: _address.text.length,
                          );
                        },
                        onOpen: (url) => _browser.load(url),
                      ),
                    ),
                  if (blocked != null)
                    Positioned.fill(
                      child: _SafetyWarning(
                        url: blocked.url,
                        verdict: blocked.verdict,
                        onBack: () => setState(
                          () => _blocked.remove(_browser.active?.id),
                        ),
                        onContinue: () {
                          final host = Uri.tryParse(blocked.url)?.host ?? '';
                          _safety.allowHost(host);
                          setState(() => _blocked.remove(_browser.active?.id));
                          _browser.load(blocked.url);
                        },
                      ),
                    ),
                  if (_suggest.active)
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: SuggestionList(
                        suggest: _suggest,
                        searchLabel: 'Search ${_settings.searchEngine.label}',
                        onOpen: _openSuggestion,
                        onSearch: (q) {
                          _addressFocus.unfocus();
                          _search(q);
                        },
                      ),
                    ),
                  if (_pull > 0)
                    Positioned(
                      top: 8 + 40 * _pull.clamp(0.0, 1.0),
                      left: 0,
                      right: 0,
                      child: IgnorePointer(
                        child: Center(child: _PullIndicator(progress: _pull)),
                      ),
                    ),
                  if (_settings.audioFloating != 'off' && _browser.anyPlaying)
                    // Only the bubble itself takes touches; the page
                    // around it gets them as usual.
                    Positioned.fill(child: MixerBubble(onTap: _showMixer)),
                  if (pending != null)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: PopupChip(
                        openerHost:
                            Uri.tryParse(pending.opener)?.host ??
                            pending.opener,
                        targetHost: Uri.tryParse(pending.target)?.host ?? '',
                        count: _pendingCount,
                        onChoice: _choose,
                      ),
                    ),
                ],
              ),
            ),
            if (_showKeyboard)
              RustKeyboard(
                core: NativeCore.load(),
                onInsert: (t) => _addressFocus.hasFocus
                    ? editController(_address, insert: t)
                    : _browser.kbCommit(t),
                onDelete: () => _addressFocus.hasFocus
                    ? editController(_address, delete: true)
                    : _browser.kbDelete(),
                onSweep: _onSweep,
                onSweepEnd: _onSweepEnd,
                onSubmit: () {
                  if (_addressFocus.hasFocus) {
                    _submit(_address.text);
                  } else {
                    _browser.kbEnter();
                  }
                },
                onHide: () {
                  if (_addressFocus.hasFocus) {
                    _addressFocus.unfocus();
                  } else {
                    _browser.hidePageKeyboard();
                  }
                  setState(() {});
                },
              ),
          ],
        ),
      ),
    );
  }
}

class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.browser,
    required this.address,
    required this.focus,
    required this.private,
    required this.blockedCount,
    required this.onShields,
    required this.tabCount,
    required this.bookmarked,
    required this.canBookmark,
    required this.hint,
    required this.onSubmit,
    required this.onTabs,
    required this.onMenu,
    required this.hasVault,
    required this.darkPages,
    required this.builtInKeyboard,
    this.selfTestRunning = false,
    this.desktop = false,
    this.zoom = 100,
    this.webPage = false,
    this.readerable = false,
    this.readerOn = false,
    this.onReader,
    this.translateShown = false,
    this.translated = false,
    this.onTranslate,
  });

  /// The translate button shows (the page is in another language, or is
  /// translated), and whether the page is translated.
  final bool translateShown;
  final bool translated;
  final VoidCallback? onTranslate;

  /// The page is an article (reader view can show it), and whether it does.
  final bool readerable;
  final bool readerOn;
  final VoidCallback? onReader;

  /// A web page (http or https) is shown, so page actions apply.
  final bool webPage;

  /// The page is shown as a desktop site.
  final bool desktop;

  /// The page zoom in percent.
  final int zoom;

  final BrowserController browser;
  final TextEditingController address;
  final FocusNode focus;
  final bool private;
  final int blockedCount;
  final VoidCallback onShields;
  final int tabCount;
  final bool bookmarked;
  final bool canBookmark;
  final String hint;
  final ValueChanged<String> onSubmit;
  final VoidCallback onTabs;
  final ValueChanged<_Menu> onMenu;
  final bool hasVault;
  final bool darkPages;
  final bool builtInKeyboard;
  final bool selfTestRunning;

  @override
  Widget build(BuildContext context) {
    PopupMenuItem<_Menu> item(
      _Menu v,
      IconData icon,
      String label, {
      bool enabled = true,
    }) => PopupMenuItem(
      value: v,
      enabled: enabled,
      child: Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 12),
          Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            onPressed: browser.canGoBack ? browser.back : null,
            icon: const Icon(Icons.arrow_back),
          ),
          if (browser.canGoForward)
            IconButton(
              tooltip: 'Forward',
              onPressed: browser.forward,
              icon: const Icon(Icons.arrow_forward),
            ),
          Expanded(
            child: TextField(
              controller: address,
              focusNode: focus,
              keyboardType: builtInKeyboard
                  ? TextInputType.none
                  : TextInputType.url,
              textInputAction: TextInputAction.go,
              autocorrect: false,
              enableSuggestions: false,
              // Ask system keyboards not to learn what is typed here.
              enableIMEPersonalizedLearning: false,
              decoration: InputDecoration(
                hintText: private ? 'Private: $hint' : hint,
                isDense: true,
                filled: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide.none,
                ),
                suffixIcon: readerable || translateShown
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (translateShown)
                            IconButton(
                              tooltip: 'Translate page',
                              isSelected: translated,
                              onPressed: onTranslate,
                              icon: const Icon(Icons.translate, size: 20),
                              selectedIcon: Icon(
                                Icons.g_translate,
                                size: 20,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                            ),
                          if (readerable)
                            IconButton(
                              tooltip: readerOn
                                  ? 'Reader view settings'
                                  : 'Reader view',
                              isSelected: readerOn,
                              onPressed: onReader,
                              icon: const Icon(
                                Icons.chrome_reader_mode_outlined,
                                size: 20,
                              ),
                              selectedIcon: const Icon(
                                Icons.chrome_reader_mode,
                                size: 20,
                              ),
                            ),
                        ],
                      )
                    : null,
                prefixIcon: IconButton(
                  tooltip: 'Shields',
                  onPressed: onShields,
                  icon: Badge(
                    isLabelVisible: blockedCount > 0,
                    label: Text(blockedCount > 999 ? '999+' : '$blockedCount'),
                    child: Icon(
                      private ? Icons.masks_outlined : Icons.shield_outlined,
                      size: 20,
                    ),
                  ),
                ),
              ),
              onSubmitted: onSubmit,
              // Select-all on focus is in selectAllOnFocus; a tap while
              // focused places the caret.
            ),
          ),
          IconButton(
            tooltip: 'Tabs',
            onPressed: onTabs,
            icon: Container(
              constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                border: Border.all(
                  color: Theme.of(context).colorScheme.onSurface,
                  width: 1.6,
                ),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                tabCount > 99 ? '∞' : '$tabCount',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          PopupMenuButton<_Menu>(
            tooltip: 'Menu',
            onSelected: onMenu,
            itemBuilder: (_) => [
              item(
                _Menu.forward,
                Icons.arrow_forward,
                'Forward',
                enabled: browser.canGoForward,
              ),
              item(
                _Menu.reload,
                browser.loading ? Icons.close : Icons.refresh,
                browser.loading ? 'Stop' : 'Reload',
              ),
              const PopupMenuDivider(),
              item(_Menu.newTab, Icons.add, 'New tab'),
              item(_Menu.newPrivate, Icons.masks_outlined, 'New private tab'),
              const PopupMenuDivider(),
              item(
                _Menu.bookmark,
                bookmarked ? Icons.bookmark : Icons.bookmark_add_outlined,
                bookmarked ? 'Remove bookmark' : 'Add bookmark',
                enabled: canBookmark,
              ),
              item(_Menu.bookmarks, Icons.bookmarks_outlined, 'Bookmarks'),
              item(_Menu.history, Icons.history, 'History'),
              item(_Menu.downloads, Icons.download_outlined, 'Downloads'),
              item(_Menu.mixer, Icons.graphic_eq, 'Sound'),
              const PopupMenuDivider(),
              item(_Menu.find, Icons.find_in_page_outlined, 'Find in page'),
              item(
                _Menu.translate,
                Icons.translate,
                'Translate page',
                enabled: webPage,
              ),
              item(
                _Menu.reader,
                Icons.chrome_reader_mode_outlined,
                browser.active?.readerOn == true
                    ? 'Reader view settings'
                    : 'Reader view',
                enabled: browser.active?.readerable == true,
              ),
              item(
                _Menu.copyAddress,
                Icons.content_copy,
                'Copy clean address',
                enabled: webPage,
              ),
              item(
                _Menu.savePdf,
                Icons.picture_as_pdf_outlined,
                'Save as PDF',
                enabled: webPage,
              ),
              item(
                _Menu.print,
                Icons.print_outlined,
                'Print',
                enabled: webPage,
              ),
              item(
                _Menu.viewSource,
                Icons.code,
                'View page source',
                enabled: webPage,
              ),
              CheckedPopupMenuItem(
                value: _Menu.desktop,
                checked: desktop,
                enabled: webPage,
                child: const Text('Desktop site'),
              ),
              item(
                _Menu.zoom,
                Icons.zoom_in,
                'Zoom ($zoom %)',
                enabled: webPage,
              ),
              const PopupMenuDivider(),
              item(
                _Menu.passwords,
                Icons.key_outlined,
                'Passwords',
                enabled: hasVault,
              ),
              CheckedPopupMenuItem(
                value: _Menu.darkMode,
                checked: darkPages,
                child: const Text('Dark mode for sites'),
              ),
              item(
                _Menu.burn,
                Icons.local_fire_department_outlined,
                'Burn everything',
              ),
              item(_Menu.settings, Icons.settings_outlined, 'Settings'),
              if (kDevBuild) ...[
                const PopupMenuDivider(),
                item(
                  _Menu.selfTest,
                  Icons.science_outlined,
                  selfTestRunning
                      ? 'Self-test running…'
                      : 'Run privacy self-test',
                  enabled: !selfTestRunning,
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// Find in page: the text, the match count, previous / next and close.
class _FindBar extends StatelessWidget {
  const _FindBar({
    required this.controller,
    required this.focus,
    required this.result,
    required this.onChanged,
    required this.onNext,
    required this.onPrevious,
    required this.onClose,
  });

  final TextEditingController controller;
  final FocusNode focus;
  final FindResult? result;
  final ValueChanged<String> onChanged;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final r = result;
    final scheme = Theme.of(context).colorScheme;
    final count = r == null
        ? ''
        : (r.total == 0 ? 'No matches' : '${r.current}/${r.total}');
    final any = r != null && r.total > 0;
    return Material(
      color: scheme.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                focusNode: focus,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(
                  hintText: 'Find in page',
                  border: InputBorder.none,
                  isDense: true,
                ),
                onChanged: onChanged,
                onSubmitted: (_) {
                  onNext();
                  focus.requestFocus();
                },
              ),
            ),
            Text(
              count,
              style: TextStyle(
                color: r != null && r.total == 0
                    ? scheme.error
                    : scheme.onSurfaceVariant,
              ),
            ),
            IconButton(
              tooltip: 'Previous match',
              onPressed: any ? onPrevious : null,
              icon: const Icon(Icons.keyboard_arrow_up),
            ),
            IconButton(
              tooltip: 'Next match',
              onPressed: any ? onNext : null,
              icon: const Icon(Icons.keyboard_arrow_down),
            ),
            IconButton(
              tooltip: 'Close find',
              onPressed: onClose,
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      ),
    );
  }
}

/// [url] without a leading "m." or "mobile.", which serve the mobile site
/// whatever the browser asks for; null when there is none.
String? desktopUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.scheme.startsWith('http')) return null;
  for (final p in const ['m.', 'mobile.']) {
    final rest = uri.host.startsWith(p) ? uri.host.substring(p.length) : '';
    if (rest.contains('.')) return uri.replace(host: rest).toString();
  }
  return null;
}

/// Page zoom: smaller, the percentage (tap: back to 100 %), bigger, close.
class _ZoomBar extends StatelessWidget {
  const _ZoomBar({
    required this.percent,
    required this.saved,
    required this.onIn,
    required this.onOut,
    required this.onReset,
    required this.onClose,
  });

  final int percent;

  /// Remembered for the site (normal tabs), or only until private tabs close.
  final bool saved;
  final VoidCallback onIn;
  final VoidCallback onOut;
  final VoidCallback onReset;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Row(
          children: [
            const Icon(Icons.zoom_in, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                saved
                    ? 'Zoom for this site'
                    : 'Zoom, not saved in private tabs',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ),
            IconButton(
              tooltip: 'Zoom out',
              onPressed: percent > SitePrefs.zoomSteps.first ? onOut : null,
              icon: const Icon(Icons.remove),
            ),
            TextButton(
              onPressed: percent == 100 ? null : onReset,
              child: Text('$percent %'),
            ),
            IconButton(
              tooltip: 'Zoom in',
              onPressed: percent < SitePrefs.zoomSteps.last ? onIn : null,
              icon: const Icon(Icons.add),
            ),
            IconButton(
              tooltip: 'Close zoom',
              onPressed: onClose,
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      ),
    );
  }
}

/// The circle that comes down while a page is pulled to reload.
class _PullIndicator extends StatelessWidget {
  const _PullIndicator({required this.progress});
  final double progress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ready = progress >= 1;
    return Material(
      elevation: 3,
      shape: const CircleBorder(),
      color: ready ? scheme.primaryContainer : scheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: SizedBox.square(
          dimension: 24,
          child: Stack(
            alignment: Alignment.center,
            children: [
              CircularProgressIndicator(
                value: progress.clamp(0.0, 1.0),
                strokeWidth: 2.5,
              ),
              Transform.rotate(
                angle: progress.clamp(0.0, 1.0) * 3.14159,
                child: Icon(
                  Icons.refresh,
                  size: 16,
                  color: ready ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Full-page warning for a page on a phishing or malware list.
class _SafetyWarning extends StatelessWidget {
  const _SafetyWarning({
    required this.url,
    required this.verdict,
    required this.onBack,
    required this.onContinue,
  });
  final String url;
  final Verdict verdict;
  final VoidCallback onBack;
  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final phishing = verdict.threat == 'phishing';
    return Material(
      color: scheme.errorContainer,
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.gpp_bad_outlined,
                size: 56,
                color: scheme.onErrorContainer,
              ),
              const SizedBox(height: 16),
              Text(
                phishing ? 'Deceptive site ahead' : 'This site spreads malware',
                style: Theme.of(context).textTheme.headlineSmall
                    ?.copyWith(color: scheme.onErrorContainer),
              ),
              const SizedBox(height: 12),
              Text(
                phishing
                    ? 'Bacchus stopped this page because ${verdict.matched} is on a phishing list. '
                          'Sites like this imitate real ones to steal passwords or payment details.'
                    : 'Bacchus stopped this page because it is on a malware list. It may try to '
                          'install harmful apps or files.',
                style: TextStyle(color: scheme.onErrorContainer),
              ),
              const SizedBox(height: 8),
              Text(
                'List: ${verdict.listName}. Checked on this device; nothing was sent anywhere.',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onErrorContainer),
              ),
              const SizedBox(height: 8),
              SelectableText(
                url,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onErrorContainer),
              ),
              const SizedBox(height: 24),
              Row(
                children: [
                  FilledButton(
                    onPressed: onBack,
                    child: const Text('Go back to safety'),
                  ),
                  const SizedBox(width: 12),
                  TextButton(
                    onPressed: onContinue,
                    child: const Text('Continue anyway'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// GeckoView embedded with hybrid composition, which handles SurfaceView-based
/// views and the keyboard best. Measuring its performance is the M0 spike.
class _GeckoView extends StatelessWidget {
  const _GeckoView();

  static const _viewType = 'bacchus/geckoview';

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return const Center(child: Text('Bacchus runs on Android only.'));
    }
    return PlatformViewLink(
      viewType: _viewType,
      surfaceFactory: (context, controller) => AndroidViewSurface(
        controller: controller as AndroidViewController,
        gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      ),
      onCreatePlatformView: (params) =>
          PlatformViewsService.initExpensiveAndroidView(
              id: params.id,
              viewType: _viewType,
              layoutDirection: TextDirection.ltr,
              creationParamsCodec: const StandardMessageCodec(),
              onFocus: () => params.onFocusChanged(true),
            )
            ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
            ..create(),
    );
  }
}

/// Saves the session when Bacchus goes to the background, where Android may
/// stop it without warning.
class _Lifecycle with WidgetsBindingObserver {
  _Lifecycle(this.onLeave);
  final VoidCallback onLeave;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      onLeave();
    }
  }
}
