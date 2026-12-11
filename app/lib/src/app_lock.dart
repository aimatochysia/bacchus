// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter/foundation.dart';

import 'app_settings.dart';
import 'core/native.dart';

/// App lock (docs/PLAN.md 3.6a): PIN and optional fingerprint to open
/// Bacchus. The PIN is kept as an Argon2id hash in the encrypted store.
class AppLock extends ChangeNotifier {
  AppLock(this._settings, this._core) {
    locked = enabled;
  }

  final AppSettings _settings;
  final NativeCore? _core;

  bool locked = false;
  // Persisted in settings, so killing the app doesn't reset them.
  int get _failures => _settings.appPinFailures;
  set _failures(int v) => _settings.appPinFailures = v;
  DateTime? get _blockedUntil {
    final ms = _settings.appPinBlockedUntil;
    return ms == 0 ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  set _blockedUntil(DateTime? t) =>
      _settings.appPinBlockedUntil = t?.millisecondsSinceEpoch ?? 0;
  DateTime? _backgroundAt;

  bool get enabled => _settings.appLock && hasPin;
  bool get hasPin => _settings.appPinHash.isNotEmpty;
  bool get useFingerprint => _settings.appLockFingerprint;

  /// First start (or lock turned on without a PIN): ask for one.
  bool get needsSetup => _settings.appLock && !hasPin && _core != null;

  Duration? get waitLeft {
    final b = _blockedUntil;
    if (b == null) return null;
    final d = b.difference(DateTime.now());
    return d.isNegative ? null : d;
  }

  Future<void> setPin(String pin) async {
    final core = _core;
    if (core == null) throw StateError('core not available');
    _settings.appPinHash =
        await core.callAsync('pin.hash', {'pin': pin}) as String;
    locked = false;
    notifyListeners();
  }

  /// Checks the PIN; after 5 wrong tries, waits grow (30 s, 1 min, 2 min...).
  Future<bool> tryPin(String pin) async {
    if (waitLeft != null) return false;
    final ok =
        await _core?.callAsync('pin.verify', {
          'stored': _settings.appPinHash,
          'pin': pin,
        }) ==
        true;
    if (ok) {
      unlock();
    } else {
      _failures++;
      if (_failures >= 5) {
        _blockedUntil = DateTime.now().add(
          // Capped at a day so the number can't overflow.
          Duration(seconds: 30 * pow(2, min(_failures - 5, 12)).toInt()),
        );
      }
      notifyListeners();
    }
    return ok;
  }

  void unlock() {
    _failures = 0;
    _blockedUntil = null;
    locked = false;
    notifyListeners();
  }

  void turnOff() {
    _settings.appLock = false;
    _settings.appPinHash = '';
    locked = false;
    notifyListeners();
  }

  void onBackground() => _backgroundAt = DateTime.now();

  /// Locks again when coming back after [AppSettings.appLockAfter].
  void onResume() {
    final t = _backgroundAt;
    _backgroundAt = null;
    if (enabled &&
        t != null &&
        DateTime.now().difference(t) >= _settings.appLockAfter) {
      locked = true;
      notifyListeners();
    }
  }
}
