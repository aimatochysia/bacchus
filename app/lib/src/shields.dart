// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'browser_controller.dart';
import 'core/store.dart';
import 'url_input.dart';

/// Shields state: the blocking extension's status and per-site settings
/// (kept in the encrypted store).
class ShieldsController extends ChangeNotifier {
  ShieldsController(this._browser, this._store) {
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
  final Map<String, Map<String, dynamic>> _sites = {};
  static const _app = MethodChannel('bacchus/app');

  Map<String, dynamic> status = const {};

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

  Future<void> _loadRfp() async {
    try {
      rfpAtStart = (await _app.invokeListMethod<String>('rfpExemptions')) ?? const [];
    } on Object {
      rfpAtStart = const [];
    }
    notifyListeners();
  }

  Map<String, dynamic> site(String url) => _sites[siteKey(url)] ?? const {};

  bool shieldsOn(String url) => site(url)['shields_off'] != true;
  bool fingerprintingRelaxed(String url) => site(url)['relax_fingerprinting'] == true;

  void _save(String url, Map<String, dynamic> settings) {
    final key = siteKey(url);
    // Start from the stored copy: popup rules are saved separately.
    Map<String, dynamic>? current;
    try {
      current = _store?.site(key);
    } on Object {
      current = null;
    }
    final merged = {...?(current ?? _sites[key]), ...settings};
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

  Future<void> setShields(String url, bool on) async {
    _save(url, {'shields_off': !on});
    await push();
  }

  /// Exempts the site (host and subdomains) from resistFingerprinting. Takes
  /// effect when Bacchus restarts.
  Future<void> setFingerprintingRelaxed(String url, bool relaxed) async {
    _save(url, {'relax_fingerprinting': relaxed});
    final hosts = <String>{};
    for (final e in _sites.entries) {
      if (e.value['relax_fingerprinting'] != true) continue;
      final h = Uri.tryParse(e.key)?.host;
      if (h != null && h.isNotEmpty) hosts.addAll([h, '*.$h']);
    }
    try {
      await _app.invokeMethod('setRfpExemptions', {'hosts': hosts.toList()..sort()});
    } on Object {
      // Not on Android.
    }
    restartNeeded = !setEquals(hosts, rfpAtStart.toSet());
    notifyListeners();
  }

  Future<void> restart() => _app.invokeMethod('restart');
  Future<void> updateLists() => _browser.shieldsUpdate();
  Future<void> refreshStatus() => _browser.shieldsStatus();

  List<String> get sitesWithShieldsOff =>
      _sites.entries.where((e) => e.value['shields_off'] == true).map((e) => e.key).toList()
        ..sort();
}
