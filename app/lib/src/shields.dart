// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_settings.dart';
import 'browser_controller.dart';
import 'core/store.dart';
import 'url_input.dart';

/// Shields state: the blocking extension's status and per-site settings
/// (kept in the encrypted store).
class ShieldsController extends ChangeNotifier {
  ShieldsController(this._browser, this._store, [this._settings]) {
    _browser.onShieldsStatus = (s) {
      status = s;
      notifyListeners();
    };
    try {
      _sites.addAll(_store?.sites() ?? const {});
    } on Object {
      // Start with defaults.
    }
    _loadRfp();
  }

  final BrowserController _browser;
  final Store? _store;
  final AppSettings? _settings;
  final Map<String, Map<String, dynamic>> _sites = {};
  static const _app = MethodChannel('bacchus/app');

  Map<String, dynamic> status = const {};

  /// More settings for the dark mode extension, which also applies the page
  /// zoom (see SitePrefs.extensionConfig).
  Map<String, Object?> Function()? darkExtra;

  /// Hosts exempted from strict fingerprinting protection, as the engine
  /// started with. Changes need a restart.
  List<String> rfpAtStart = const [];
  bool restartNeeded = false;

  bool get ready => status['ready'] == true;
  int get rules => (status['rules'] as num?)?.toInt() ?? 0;
  DateTime? get updated {
    final t = (status['updated'] as num?)?.toInt() ?? 0;
    return t == 0 ? null : DateTime.fromMillisecondsSinceEpoch(t);
  }

  String get source => status['source'] as String? ?? '';
  Map<String, dynamic> get errors =>
      Map<String, dynamic>.from(status['errors'] as Map? ?? const {});
  bool get updating => status['updating'] == true;

  /// The active blocking engine: 'shields' or 'ubo' (uBlock Origin).
  String get engine => status['engine'] == 'ubo' ? 'ubo' : 'shields';

  Future<void> _loadRfp() async {
    try {
      rfpAtStart =
          (await _app.invokeListMethod<String>('rfpExemptions')) ?? const [];
    } on Object {
      rfpAtStart = const [];
    }
    notifyListeners();
  }

  Map<String, dynamic> site(String url) => _sites[siteKey(url)] ?? const {};

  bool shieldsOn(String url) => site(url)['shields_off'] != true;
  bool fingerprintingRelaxed(String url) =>
      site(url)['relax_fingerprinting'] == true;

  void _save(String url, Map<String, dynamic> settings) {
    final key = siteKey(url);
    // Start from the stored copy: popup rules are saved separately.
    Map<String, dynamic>? current;
    try {
      current = _store?.site(key);
    } on Object {
      current = null;
    }
    final merged = {...?(current ?? _sites[key]), ...settings}
      ..removeWhere((k, v) => v == null);
    _sites[key] = merged;
    try {
      _store?.setSite(key, merged);
    } on Object {
      // Kept for this session.
    }
    notifyListeners();
  }

  /// Sends the per-site config to the extension.
  Future<void> push() async {
    final off = _sites.entries
        .where((e) => e.value['shields_off'] == true)
        .map((e) => e.key)
        .toList();
    try {
      await _browser.shieldsConfig(enabled: true, shieldsOff: off);
    } on Object {
      // No engine (host tests).
    }
  }

  /// Per-site dark mode: null follows the global switch.
  bool? darkOverride(String url) => site(url)['dark_mode'] as bool?;
  bool darkOn(String url) =>
      darkOverride(url) ?? (_settings?.darkPages ?? false);

  Future<void> setDarkOverride(String url, bool? on) async {
    final key = siteKey(url);
    _save(url, {'dark_mode': on});
    if (on == null) _sites[key]?.remove('dark_mode');
    await pushDark();
  }

  /// Sends the dark mode settings to the engine. [force] turns it on for
  /// every site, ignoring per-site choices (self-test only).
  Future<void> pushDark({bool force = false}) async {
    final s = _settings;
    final sites = <String, bool>{
      if (!force)
        for (final e in _sites.entries)
          if (e.value['dark_mode'] is bool) e.key: e.value['dark_mode'] as bool,
    };
    try {
      await _browser.darkConfig({
        'enabled': force || (s?.darkPages ?? false),
        'brightness': s?.darkBrightness ?? 100,
        'contrast': s?.darkContrast ?? 100,
        'sepia': s?.darkSepia ?? 0,
        'grayscale': 0,
        'sites': sites,
        ...?darkExtra?.call(),
      });
    } on Object {
      // No engine (host tests).
    }
    notifyListeners();
  }

  Future<void> setShields(String url, bool on) async {
    _save(url, {'shields_off': !on});
    await push();
  }

  /// Exempts the site (its main domain and subdomains) from
  /// resistFingerprinting. Takes
  /// effect when Bacchus restarts.
  Future<void> setFingerprintingRelaxed(String url, bool relaxed) async {
    _save(url, {'relax_fingerprinting': relaxed});
    final hosts = <String>{};
    for (final e in _sites.entries) {
      if (e.value['relax_fingerprinting'] != true) continue;
      final h = Uri.tryParse(e.key)?.host;
      if (h == null || h.isEmpty) continue;
      // Gecko exempts a page only when its partition key (the main domain
      // of the tab's top-level site) is exempt too, so a subdomain alone is
      // never relaxed. List the main domain as well.
      final main = mainDomain(e.key);
      hosts.addAll([
        h,
        '*.$h',
        if (main.isNotEmpty) ...[main, '*.$main'],
      ]);
    }
    try {
      await _app.invokeMethod('setRfpExemptions', {
        'hosts': hosts.toList()..sort(),
      });
    } on Object {
      // Not on Android.
    }
    restartNeeded = !setEquals(hosts, rfpAtStart.toSet());
    notifyListeners();
  }

  Future<void> restart() => _app.invokeMethod('restart');
  Future<void> updateLists() => _browser.shieldsUpdate();
  Future<void> refreshStatus() => _browser.shieldsStatus();

  /// Forgets every per-site setting (burn).
  Future<void> clearAll() async {
    _sites.clear();
    try {
      await _app.invokeMethod('setRfpExemptions', {'hosts': <String>[]});
    } on Object {
      // Not on Android.
    }
    restartNeeded = rfpAtStart.isNotEmpty;
    await push();
    await pushDark();
  }

  /// Forgets one site's settings.
  Future<void> forget(String url) async {
    final key = siteKey(url);
    _sites.remove(key);
    try {
      _store?.setSite(key, const {});
    } on Object {
      // Ignore.
    }
    await push();
    await pushDark();
  }

  List<String> get sitesWithShieldsOff =>
      _sites.entries
          .where((e) => e.value['shields_off'] == true)
          .map((e) => e.key)
          .toList()
        ..sort();
}
