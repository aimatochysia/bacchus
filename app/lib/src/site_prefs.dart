// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';

import 'app_settings.dart';
import 'core/store.dart';
import 'url_input.dart';

/// Desktop site and page zoom, remembered per main domain (youtube.com
/// covers m.youtube.com and every page of it).
///
/// Normal tabs save them in the encrypted store, next to the other site
/// settings. Private tabs use what was saved but never save: their changes
/// last until the last private tab closes.
class SitePrefs extends ChangeNotifier {
  SitePrefs(this._store, this._settings);

  final Store? _store;
  final AppSettings _settings;

  /// Zoom steps offered by the menu and Ctrl+plus / Ctrl+minus, in percent.
  static const zoomSteps = [
    30, 50, 67, 80, 90, 100, 110, 120, 133, 150, 170, 200, 240, 300, //
  ];

  /// Without a store (it couldn't be opened), choices last for this run.
  bool get _memoryOnly => _store == null;

  final Map<String, int> _privateZoom = {};
  final Map<String, bool> _privateDesktop = {};

  // Normal tabs when there is no store.
  final Map<String, int> _memZoom = {};
  final Map<String, bool> _memDesktop = {};

  Map<String, int> _zoomMap(bool private) => private ? _privateZoom : _memZoom;
  Map<String, bool> _desktopMap(bool private) =>
      private ? _privateDesktop : _memDesktop;

  /// Saved entries, keyed like other site settings (https://main.domain).
  static String _key(String domain) => 'https://$domain';

  Map<String, dynamic> _saved(String domain) {
    if (domain.isEmpty) return const {};
    try {
      return _store?.site(_key(domain)) ?? const {};
    } on Object {
      return const {};
    }
  }

  void _save(String domain, String field, Object? value) {
    final store = _store;
    if (store == null || domain.isEmpty) return;
    try {
      final s = Map<String, dynamic>.from(store.site(_key(domain)));
      if (value == null) {
        s.remove(field);
      } else {
        s[field] = value;
      }
      store.setSite(_key(domain), s);
    } on Object {
      // Not saved; the page still uses it.
    }
  }

  // ---- zoom ----

  int _savedZoom(String domain) {
    final z = _saved(domain)['zoom'];
    return z is num ? z.toInt().clamp(30, 300) : 100;
  }

  /// Zoom for [url] in percent.
  int zoomFor(String url, {required bool private}) {
    final d = mainDomain(url);
    final mem = _zoomMap(private);
    if ((private || _memoryOnly) && mem.containsKey(d)) return mem[d]!;
    return _savedZoom(d);
  }

  void setZoom(String url, int percent, {required bool private}) {
    final d = mainDomain(url);
    if (d.isEmpty) return;
    final z = percent.clamp(30, 300);
    if (private || _memoryOnly) {
      _zoomMap(private)[d] = z;
    } else {
      _save(d, 'zoom', z == 100 ? null : z);
    }
    notifyListeners();
  }

  /// The next zoom step in or out from the current zoom of [url].
  int step(String url, {required bool private, required bool zoomIn}) {
    final now = zoomFor(url, private: private);
    if (zoomIn) {
      return zoomSteps.firstWhere((s) => s > now, orElse: () => zoomSteps.last);
    }
    return zoomSteps.lastWhere((s) => s < now, orElse: () => zoomSteps.first);
  }

  // ---- desktop site ----

  /// Whether [url] loads as a desktop site.
  bool desktopFor(String url, {required bool private}) {
    final d = mainDomain(url);
    if (d.isEmpty) return _settings.alwaysDesktop;
    final mem = _desktopMap(private);
    if ((private || _memoryOnly) && mem.containsKey(d)) return mem[d]!;
    final v = _saved(d)['desktop'];
    return v is bool ? v : _settings.alwaysDesktop;
  }

  void setDesktop(String url, bool on, {required bool private}) {
    final d = mainDomain(url);
    if (d.isEmpty) return;
    if (private || _memoryOnly) {
      _desktopMap(private)[d] = on;
    } else {
      // The same as the app setting: nothing to remember.
      _save(d, 'desktop', on == _settings.alwaysDesktop ? null : on);
    }
    notifyListeners();
  }

  // ---- lists, reset and burn ----

  /// Saved zoom levels and desktop choices, by main domain.
  List<({String domain, int? zoom, bool? desktop})> saved() {
    final out = <({String domain, int? zoom, bool? desktop})>[];
    Map<String, Map<String, dynamic>> all;
    try {
      all = _store?.sites() ?? const {};
    } on Object {
      all = const {};
    }
    for (final e in all.entries) {
      final z = e.value['zoom'];
      final dt = e.value['desktop'];
      if (z is! num && dt is! bool) continue;
      out.add((
        domain: Uri.tryParse(e.key)?.host ?? e.key,
        zoom: z is num ? z.toInt() : null,
        desktop: dt is bool ? dt : null,
      ));
    }
    out.sort((a, b) => a.domain.compareTo(b.domain));
    return out;
  }

  /// Forgets the zoom and desktop choice for [domain] (a main domain).
  void reset(String domain, {bool zoom = true, bool desktop = true}) {
    if (zoom) {
      _memZoom.remove(domain);
      _save(domain, 'zoom', null);
    }
    if (desktop) {
      _memDesktop.remove(domain);
      _save(domain, 'desktop', null);
    }
    notifyListeners();
  }

  /// "Forget this site": the main domain's zoom and desktop choice too.
  void forget(String url) {
    final d = mainDomain(url);
    for (final m in [_privateZoom, _memZoom]) {
      m.remove(d);
    }
    for (final m in [_privateDesktop, _memDesktop]) {
      m.remove(d);
    }
    reset(d);
  }

  /// The last private tab closed: private choices are gone.
  void clearPrivate() {
    if (_privateZoom.isEmpty && _privateDesktop.isEmpty) return;
    _privateZoom.clear();
    _privateDesktop.clear();
    notifyListeners();
  }

  /// Burn: the store's site settings are cleared by the caller.
  void clearAll() {
    _privateZoom.clear();
    _privateDesktop.clear();
    _memZoom.clear();
    _memDesktop.clear();
    notifyListeners();
  }

  /// For the dark mode extension, which applies the zoom in pages.
  Map<String, Object?> extensionConfig() {
    final zoom = <String, int>{..._memZoom};
    for (final s in saved()) {
      if (s.zoom != null && s.zoom != 100) zoom[s.domain] = s.zoom!;
    }
    return {'zoom': zoom, 'privateZoom': Map<String, int>.of(_privateZoom)};
  }
}
