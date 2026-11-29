// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart';

/// Fingerprint and screen protection (Auth.kt).
class Auth {
  static const _ch = MethodChannel('bacchus/auth');

  static Future<bool> available() async {
    try {
      return await _ch.invokeMethod<bool>('available') ?? false;
    } on Object {
      return false;
    }
  }

  /// True on a fingerprint match, false if cancelled.
  static Future<bool> authenticate(String title) async =>
      await _ch.invokeMethod<bool>('authenticate', {'title': title}) ?? false;

  static Future<bool> hasVaultKey() async {
    try {
      return await _ch.invokeMethod<bool>('hasVaultKey') ?? false;
    } on Object {
      return false;
    }
  }

  /// Wraps the vault KEK with a fingerprint-bound key. False if cancelled.
  static Future<bool> wrapVaultKey(String kekHex) async =>
      await _ch.invokeMethod<bool>('wrapVaultKey', {'kek': kekHex}) ?? false;

  /// The KEK after a fingerprint match, or null if cancelled.
  static Future<String?> unwrapVaultKey() =>
      _ch.invokeMethod<String>('unwrapVaultKey');

  static Future<void> forgetVaultKey() => _ch.invokeMethod('forgetVaultKey');

  /// Whether screenshots are blocked now (smoke test).
  static Future<bool> isSecure() async {
    try {
      return await _ch.invokeMethod<bool>('isSecure') ?? false;
    } on Object {
      return false;
    }
  }

  /// Why screenshots are blocked now (lock screen, vault, private tab).
  static final Set<String> _secureFor = {};

  /// Blocks screenshots and the recents preview while secrets are shown or
  /// a private tab is in front. Each [reason] turns it on or off for
  /// itself; the window stays secure while any reason holds.
  static Future<void> setSecure(bool on, {String reason = 'secret'}) async {
    final before = _secureFor.isNotEmpty;
    if (on) {
      _secureFor.add(reason);
    } else {
      _secureFor.remove(reason);
    }
    final now = _secureFor.isNotEmpty;
    if (now == before) return;
    try {
      await _ch.invokeMethod('setSecure', {'on': now});
    } on Object {
      // Not on Android.
    }
  }
}
