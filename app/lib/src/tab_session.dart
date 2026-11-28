// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'app_settings.dart';
import 'browser_controller.dart';
import 'core/store.dart';

/// Session restore and recently closed tabs, for normal tabs only.
///
/// Open tabs (with their back/forward history) are saved to the encrypted
/// store a moment after they change, so a crash loses at most a second or
/// two. Closed tabs go on a list of [maxClosed]; it survives a restart when
/// [AppSettings.keepClosedTabs] is on, otherwise it lives in memory only.
class TabSession extends ChangeNotifier {
  TabSession(
    this._browser,
    this._store,
    this._settings, {
    this.saveDelay = const Duration(seconds: 2),
  }) {
    _browser.onTabClosed = _closed;
    _browser.onSessionState = (_) => _schedule();
    _browser.addListener(_onBrowser);
    _settings.addListener(_onSettings);
    _keepClosed = _keepWanted;
    _restoreOn = _restoreWanted;
    try {
      final saved = _store?.tabs();
      if (saved != null && _keepClosed) _closedTabs.addAll(saved.closed);
      // Turned off since the last run: forget what was kept.
      if (saved != null && !_keepClosed && saved.closed.isNotEmpty) {
        _store?.clearClosedTabs();
      }
    } on Object {
      // A broken store must not stop the browser from starting.
    }
  }

  static const maxClosed = 25;

  final BrowserController _browser;
  final Store? _store;
  final AppSettings _settings;
  final Duration saveDelay;
  final List<SavedTab> _closedTabs = [];
  Timer? _timer;
  String _lastSaved = '';
  late bool _keepClosed;
  late bool _restoreOn;

  // With "Burn when leaving" on nothing about tabs is written to disk: it
  // would only be burned at the next start anyway.
  bool get _restoreWanted => _settings.restoreTabs && !_settings.burnOnExit;
  bool get _keepWanted => _settings.keepClosedTabs && !_settings.burnOnExit;

  /// Recently closed normal tabs, newest first.
  List<SavedTab> get closed => List.unmodifiable(_closedTabs);

  /// Opens the tabs saved last time, if restoring is on. Returns how many
  /// came back. Only the selected one loads now; the rest load when picked.
  Future<int> restore() async {
    if (!_restoreWanted) return 0;
    final SavedTabs saved;
    try {
      saved = _store?.tabs() ?? SavedTabs(const [], 0, const []);
    } on Object {
      return 0;
    }
    if (saved.open.isEmpty) return 0;
    final ids = <int>[];
    for (final t in saved.open) {
      ids.add(
        await _browser.newTab(
          url: t.url,
          title: t.title,
          state: t.state,
          select: false,
        ),
      );
    }
    await _browser.selectTab(ids[saved.selected.clamp(0, ids.length - 1)]);
    _lastSaved = _signature();
    return ids.length;
  }

  /// Reopens closed tab [index] (0 = most recent) in a new selected tab.
  Future<int?> reopen([int index = 0]) async {
    if (index < 0 || index >= _closedTabs.length) return null;
    final t = _closedTabs.removeAt(index);
    if (_keepClosed) {
      try {
        _store?.takeClosedTab(index);
      } on Object {
        // The in-memory list is what the user sees.
      }
    }
    notifyListeners();
    return _browser.newTab(url: t.url, title: t.title, state: t.state);
  }

  /// Empties the recently closed list.
  void clearClosed() {
    _closedTabs.clear();
    try {
      _store?.clearClosedTabs();
    } on Object {
      // Ignore.
    }
    notifyListeners();
  }

  /// Burn: forget the saved session and the closed tabs.
  void clear() {
    _timer?.cancel();
    _closedTabs.clear();
    _lastSaved = '';
    try {
      _store?.clearTabs();
    } on Object {
      // Ignore.
    }
    notifyListeners();
  }

  /// Saves the open tabs now (before the app may be killed).
  void flush() {
    _timer?.cancel();
    _save();
  }

  void _closed(TabState t) {
    if (t.private || !_worthKeeping(t.url)) return;
    final tab = SavedTab(t.url, t.title, state: t.sessionState);
    _closedTabs.insert(0, tab);
    if (_closedTabs.length > maxClosed) _closedTabs.removeLast();
    if (_keepClosed) {
      try {
        _store?.addClosedTab(tab);
      } on Object {
        // Kept in memory.
      }
    }
    notifyListeners();
    _schedule();
  }

  static bool _worthKeeping(String url) =>
      url.startsWith('http://') || url.startsWith('https://');

  void _onBrowser() => _schedule();

  void _onSettings() {
    final keep = _keepWanted;
    if (keep != _keepClosed) {
      _keepClosed = keep;
      try {
        if (keep) {
          // Oldest first, so the newest ends up first again.
          for (final t in _closedTabs.reversed) {
            _store?.addClosedTab(t);
          }
        } else {
          _store?.clearClosedTabs();
        }
      } on Object {
        // Ignore.
      }
    }
    final restore = _restoreWanted;
    if (restore != _restoreOn) {
      _restoreOn = restore;
      _lastSaved = '';
      flush();
    }
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(saveDelay, _save);
  }

  List<TabState> get _normal => [
    for (final t in _browser.tabs)
      if (!t.private && _worthKeeping(t.url)) t,
  ];

  String _signature() {
    final n = _normal;
    final sel = n.indexWhere((t) => t.id == _browser.active?.id);
    return '$_restoreOn|$sel|${n.map((t) => '${t.url}\u0000${t.sessionState}').join('\u0001')}';
  }

  void _save() {
    final sig = _signature();
    if (sig == _lastSaved) return;
    _lastSaved = sig;
    final n = _normal;
    final open = _restoreOn
        ? [for (final t in n) SavedTab(t.url, t.title, state: t.sessionState)]
        : const <SavedTab>[];
    final sel = n.indexWhere((t) => t.id == _browser.active?.id);
    try {
      _store?.setOpenTabs(open, sel < 0 ? n.length - 1 : sel);
    } on Object {
      // Try again on the next change.
      _lastSaved = '';
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _browser.removeListener(_onBrowser);
    _settings.removeListener(_onSettings);
    if (_browser.onTabClosed == _closed) _browser.onTabClosed = null;
    _browser.onSessionState = null;
    super.dispose();
  }
}
