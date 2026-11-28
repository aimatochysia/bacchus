// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_settings.dart';
import 'browser_controller.dart';
import 'core/store.dart';
import 'downloads.dart';
import 'downloads_sheet.dart';
import 'library_screen.dart';
import 'popup_chip.dart';
import 'popup_policy.dart';
import 'safety.dart';
import 'self_test.dart';
import 'self_test_sheet.dart';
import 'settings_screen.dart';
import 'shields.dart';
import 'shields_sheet.dart';
import 'tabs_sheet.dart';
import 'url_input.dart';

/// Colors for private tabs: always dark, so a private tab is obvious.
final privateTheme = ThemeData(
  colorSchemeSeed: const Color(0xFF5B1A8C),
  brightness: Brightness.dark,
);

enum _Menu {
  forward,
  reload,
  newTab,
  newPrivate,
  bookmark,
  bookmarks,
  history,
  downloads,
  settings,
  selfTest,
}

class BrowserScreen extends StatefulWidget {
  const BrowserScreen({super.key, this.controller, this.store, this.safety});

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
  late final BrowserController _browser = widget.controller ?? BrowserController();
  late final AppSettings _settings = AppSettings(widget.store);
  late final PopupPolicy _policy = PopupPolicy(widget.store);
  late final Safety _safety = widget.safety ?? Safety(null);
  late final ShieldsController _shields = ShieldsController(_browser, _store);
  late final DownloadsController _downloads = DownloadsController(_browser, _safety, _settings)
    ..onReady = _onDownloadReady;

  /// Pages blocked by the safety lists, per tab, until the user moves on.
  final Map<int, ({String url, Verdict verdict})> _blocked = {};
  final _address = TextEditingController();
  final _addressFocus = FocusNode();

  PopupRequest? _pending;
  int _pendingCount = 0;
  int _silentlyBlocked = 0;
  Timer? _chipTimer;
  bool _openingTab = false;
  late final SelfTestRun _selfTest = SelfTestRun(_browser, appChecks: _appChecks)
    ..addListener(_onSelfTest);

  Store? get _store => widget.store;

  @override
  void initState() {
    super.initState();
    _browser.addListener(_onBrowserChanged);
    _browser.onPopup = _onPopup;
    _browser.onPageLoaded = _recordVisit;
    _browser.onCheckLoad = _checkLoad;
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
    _ensureTab().then((_) => _updateListsIfDue());
  }

  Future<void> _updateListsIfDue({bool force = false}) async {
    if (!_safety.available || (!force && !_settings.listsDue)) return;
    final n = await _safety.update((url) => _browser.fetch(url));
    if (n > 0) _settings.listsUpdated = DateTime.now();
  }

  Future<bool> _checkLoad(int tab, String url) async {
    final v = _safety.checkUrl(url);
    if (v == null) return true;
    setState(() => _blocked[tab] = (url: url, verdict: v));
    return false;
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
      builder: (_) =>
          ShieldsSheet(browser: _browser, shields: _shields, popupsBlocked: _silentlyBlocked),
    );
    _shields.refreshStatus().catchError((_) {});
  }

  void _showDownloads() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => DownloadsSheet(downloads: _downloads, virusTotalOn: _settings.virusTotal),
    );
  }

  /// There is always at least one tab; closing the last opens a fresh one.
  Future<void> _ensureTab() async {
    if (_browser.tabs.isNotEmpty || _openingTab) return;
    _openingTab = true;
    try {
      await _browser.newTab(url: _settings.homeUrl);
    } on Object {
      // No engine (tests on the host): stay empty.
    } finally {
      _openingTab = false;
    }
  }

  void _onBrowserChanged() {
    if (!_addressFocus.hasFocus) {
      _address.text = displayUrl(_browser.url, query: _browser.active?.query);
    }
    if (_browser.tabs.isEmpty) _ensureTab();
    _blocked.removeWhere((id, _) => _browser.tab(id) == null);
    if (!_browser.tabs.any((t) => t.private)) _downloads.discardPrivate();
    setState(() {});
  }

  void _recordVisit(TabState t) {
    final store = _store;
    if (store == null || t.private || _selfTest.running || !_settings.saveHistory) return;
    final uri = Uri.tryParse(t.url);
    if (uri == null || !(uri.scheme == 'https' || uri.scheme == 'http')) return;
    try {
      store.visit(t.url, t.title, query: _settings.saveQueries ? t.query : null);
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
        _chipTimer = Timer(const Duration(seconds: 8), () => _choose(PopupChoice.deny));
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
  List<SelfTestResult> _appChecks() {
    SelfTestResult r(String id, String name, bool ok, String detail, {bool info = false}) =>
        SelfTestResult(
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
        store != null ? 'key from Android Keystore' : 'not available: nothing is saved',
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
          r('store_rw', 'Store write and read back', back == v, back == v ? 'ok' : 'got $back'),
        );
      } on Object catch (e) {
        out.add(r('store_rw', 'Store write and read back', false, '$e'));
      }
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
    out.add(
      SelfTestResult(
        'Safety lists',
        'lists_loaded',
        'Phishing and malware lists loaded',
        _safety.available && _safety.total > 0 ? TestStatus.pass : TestStatus.fail,
        !_safety.available
            ? 'lists not available'
            : '${c['phishing_hosts'] ?? 0} phishing domains, ${c['malware_urls'] ?? 0} malware URLs, '
                  '${c['malware_hosts'] ?? 0} malware hosts, ${c['malware_hashes'] ?? 0} hashes; '
                  'updated ${_settings.listsUpdated?.toIso8601String() ?? 'never'}'
                  '${_safety.lastError.isEmpty ? '' : '; errors ${_safety.lastError}'}',
      ),
    );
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
    out.add(
      SelfTestResult(
        'Shields',
        'sites_off',
        'Sites with shields off',
        TestStatus.info,
        sh.sitesWithShieldsOff.isEmpty ? 'none' : sh.sitesWithShieldsOff.join(', '),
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
      r('popup_rules', 'Remembered popup rules', true, '${_policy.rules.length}', info: true),
    );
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
      builder: (_) => SelfTestSheet(run: _selfTest, onOpen: _browser.load, onRerun: _runSelfTest),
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
    _browser.newTab(url: _settings.homeUrl, private: private);
  }

  Bookmark? _currentBookmark() {
    final t = _browser.active;
    if (t == null || _store == null) return null;
    try {
      return _store!.bookmarks().where((b) => b.url == t.url && b.query == t.query).firstOrNull;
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
        store.addBookmark(t.url, t.query != null ? 'Search: ${t.query}' : t.title, query: t.query);
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(existing != null ? 'Bookmark removed' : 'Bookmarked')));
    } on Object catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Bookmark failed: $e')));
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
      case _Menu.settings:
        _push(
          SettingsScreen(
            settings: _settings,
            popups: _policy,
            safety: _safety,
            onUpdateLists: () => _updateListsIfDue(force: true),
          ),
        );
      case _Menu.selfTest:
        _runSelfTest();
    }
  }

  void _showTabs() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => TabsSheet(browser: _browser, onNewTab: _newTab),
    );
  }

  @override
  void dispose() {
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
      canBookmark: _store != null && _browser.url.startsWith('http'),
      hint: 'Search ${_settings.searchEngine.label} or type an address',
      onSubmit: _submit,
      onTabs: _showTabs,
      onMenu: _onMenu,
      selfTestRunning: _selfTest.running,
    );
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            if (private)
              Theme(
                data: privateTheme,
                child: Builder(
                  builder: (c) =>
                      ColoredBox(color: Theme.of(c).colorScheme.surface, child: toolbar),
                ),
              )
            else
              toolbar,
            if (_browser.loading)
              LinearProgressIndicator(value: _browser.progress / 100, minHeight: 2),
            Expanded(
              child: Stack(
                children: [
                  const Positioned.fill(child: _GeckoView()),
                  if (blocked != null)
                    Positioned.fill(
                      child: _SafetyWarning(
                        url: blocked.url,
                        verdict: blocked.verdict,
                        onBack: () => setState(() => _blocked.remove(_browser.active?.id)),
                        onContinue: () {
                          final host = Uri.tryParse(blocked.url)?.host ?? '';
                          _safety.allowHost(host);
                          setState(() => _blocked.remove(_browser.active?.id));
                          _browser.load(blocked.url);
                        },
                      ),
                    ),
                  if (pending != null)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: PopupChip(
                        openerHost: Uri.tryParse(pending.opener)?.host ?? pending.opener,
                        targetHost: Uri.tryParse(pending.target)?.host ?? '',
                        count: _pendingCount,
                        onChoice: _choose,
                      ),
                    ),
                ],
              ),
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
    this.selfTestRunning = false,
  });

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
  final bool selfTestRunning;

  @override
  Widget build(BuildContext context) {
    PopupMenuItem<_Menu> item(_Menu v, IconData icon, String label, {bool enabled = true}) =>
        PopupMenuItem(
          value: v,
          enabled: enabled,
          child: Row(children: [Icon(icon, size: 20), const SizedBox(width: 12), Text(label)]),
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
          Expanded(
            child: TextField(
              controller: address,
              focusNode: focus,
              keyboardType: TextInputType.url,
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
                prefixIcon: IconButton(
                  tooltip: 'Shields',
                  onPressed: onShields,
                  icon: Badge(
                    isLabelVisible: blockedCount > 0,
                    label: Text(blockedCount > 999 ? '999+' : '$blockedCount'),
                    child: Icon(
                      private ? Icons.visibility_off_outlined : Icons.shield_outlined,
                      size: 20,
                    ),
                  ),
                ),
              ),
              onSubmitted: onSubmit,
              onTap: () => address.selection = TextSelection(
                baseOffset: 0,
                extentOffset: address.text.length,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Tabs',
            onPressed: onTabs,
            icon: Container(
              constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                border: Border.all(color: Theme.of(context).colorScheme.onSurface, width: 1.6),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                tabCount > 99 ? '∞' : '$tabCount',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          PopupMenuButton<_Menu>(
            tooltip: 'Menu',
            onSelected: onMenu,
            itemBuilder: (_) => [
              item(_Menu.forward, Icons.arrow_forward, 'Forward', enabled: browser.canGoForward),
              item(
                _Menu.reload,
                browser.loading ? Icons.close : Icons.refresh,
                browser.loading ? 'Stop' : 'Reload',
              ),
              const PopupMenuDivider(),
              item(_Menu.newTab, Icons.add, 'New tab'),
              item(_Menu.newPrivate, Icons.visibility_off_outlined, 'New private tab'),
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
              item(_Menu.settings, Icons.settings_outlined, 'Settings'),
              if (kDevBuild) ...[
                const PopupMenuDivider(),
                item(
                  _Menu.selfTest,
                  Icons.science_outlined,
                  selfTestRunning ? 'Self-test running…' : 'Run privacy self-test',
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
              Icon(Icons.gpp_bad_outlined, size: 56, color: scheme.onErrorContainer),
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
                  FilledButton(onPressed: onBack, child: const Text('Go back to safety')),
                  const SizedBox(width: 12),
                  TextButton(onPressed: onContinue, child: const Text('Continue anyway')),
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
