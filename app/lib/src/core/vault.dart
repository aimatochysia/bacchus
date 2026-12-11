// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'native.dart';

class LoginItem {
  LoginItem(
    this.id,
    this.origin,
    this.username,
    this.notes,
    this.updated, [
    this.password,
  ]);
  final int id;
  final String origin;
  final String username;
  final String notes;
  final DateTime updated;

  /// Only filled by [VaultService.get] and [VaultService.find].
  final String? password;

  factory LoginItem.fromJson(Map<String, dynamic> j) => LoginItem(
    j['id'] as int,
    j['origin'] as String,
    j['username'] as String? ?? '',
    j['notes'] as String? ?? '',
    DateTime.fromMillisecondsSinceEpoch(
      ((j['updated'] as num?)?.toInt() ?? 0) * 1000,
    ),
    j['password'] as String?,
  );

  String get host => Uri.tryParse(origin)?.host ?? origin;
}

/// The password vault in the Rust core (Argon2id + XChaCha20-Poly1305).
/// Passwords stay in Rust; Dart only sees one when it is shown or filled.
class VaultService extends ChangeNotifier {
  VaultService(this._core, this.path);
  final NativeCore _core;
  final String path;

  bool exists = false;
  bool unlocked = false;
  int count = 0;
  DateTime? _lastUse;

  /// Locks after this much time without use.
  Duration autoLock = const Duration(minutes: 5);

  void refresh() {
    final s = Map<String, dynamic>.from(
      _core.call('vault.status', {'path': path}) as Map,
    );
    exists = s['exists'] == true;
    unlocked = s['unlocked'] == true;
    count = (s['count'] as num).toInt();
    notifyListeners();
  }

  Timer? _idleTimer;
  DateTime? _backgroundAt;

  /// Locks when the app has been in the background at least this long.
  Duration backgroundLock = const Duration(minutes: 1);

  void _touch() {
    _lastUse = DateTime.now();
    // Checked while the app is open too, not only on resume.
    _idleTimer ??= Timer.periodic(
      const Duration(seconds: 15),
      (_) => lockIfIdle(),
    );
  }

  /// Counts as use (e.g. the user picked a login to fill). Autofill lookups
  /// by the engine don't, or browsing would keep the vault open forever.
  void markUsed() {
    if (unlocked) _touch();
  }

  /// Locks if idle for longer than [autoLock], or if the app was in the
  /// background for [backgroundLock] or more.
  void lockIfIdle() {
    final last = _lastUse;
    final bg = _backgroundAt;
    final now = DateTime.now();
    if (!unlocked) return;
    if ((last != null && now.difference(last) > autoLock) ||
        (bg != null && now.difference(bg) >= backgroundLock)) {
      lock();
    }
  }

  /// App went to the background.
  void onBackground() => _backgroundAt = DateTime.now();

  /// App came back.
  void onResume() {
    lockIfIdle();
    _backgroundAt = null;
  }

  Future<void> create(String password) async {
    await _core.callAsync('vault.create', {'path': path, 'password': password});
    _touch();
    refresh();
  }

  Future<void> unlock(String password) async {
    await _core.callAsync('vault.unlock', {'path': path, 'password': password});
    _touch();
    refresh();
  }

  Future<void> unlockWithKek(String kekHex) async {
    await _core.callAsync('vault.unlock_kek', {'path': path, 'kek': kekHex});
    _touch();
    refresh();
  }

  void lock() {
    _idleTimer?.cancel();
    _idleTimer = null;
    _core.call('vault.lock');
    refresh();
  }

  /// The KEK, for wrapping with a biometric Keystore key.
  String kek() => _core.call('vault.kek') as String;

  List<LoginItem> list({String? search}) {
    _touch();
    return (_core.call('vault.list', {'search': search}) as List)
        .map((e) => LoginItem.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  LoginItem get(int id) {
    _touch();
    return LoginItem.fromJson(
      Map<String, dynamic>.from(_core.call('vault.get', {'id': id}) as Map),
    );
  }

  /// Logins for exactly this origin. A lookup, not use: the idle timer
  /// keeps running.
  List<LoginItem> find(String origin) {
    if (!unlocked) return const [];
    return (_core.call('vault.find', {'origin': origin}) as List)
        .map((e) => LoginItem.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// Logins for a domain and its subdomains (how the engine asks for them:
  /// "example.com" also finds accounts.example.com). Not counted as use.
  List<LoginItem> findDomain(String domain) {
    if (!unlocked) return const [];
    return (_core.call('vault.findDomain', {'domain': domain}) as List)
        .map((e) => LoginItem.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  int add({
    required String origin,
    String username = '',
    required String password,
    String notes = '',
  }) {
    _touch();
    final id = _core.call('vault.add', {
      'origin': origin,
      'username': username,
      'password': password,
      'notes': notes,
    }) as int;
    refresh();
    return id;
  }

  void update(
    int id, {
    required String origin,
    String username = '',
    required String password,
    String notes = '',
  }) {
    _touch();
    _core.call('vault.update', {
      'id': id,
      'origin': origin,
      'username': username,
      'password': password,
      'notes': notes,
    });
    notifyListeners();
  }

  void remove(int id) {
    _touch();
    _core.call('vault.remove', {'id': id});
    refresh();
  }

  Future<void> changePassword(String old, String now) =>
      _core.callAsync('vault.change_password', {'old': old, 'new': now});

  Future<String> exportEncrypted(String password) async =>
      await _core.callAsync('vault.export_encrypted', {'password': password})
          as String;

  Future<int> importEncrypted(String hexData, String password) async {
    final n = await _core.callAsync('vault.import_encrypted', {
      'data': hexData,
      'password': password,
    }) as int;
    refresh();
    return n;
  }

  String exportCsv() => _core.call('vault.export_csv') as String;

  int importCsv(String text) {
    final n = _core.call('vault.import_csv', {'text': text}) as int;
    refresh();
    return n;
  }

  void wipe() {
    _core.call('vault.wipe', {'path': path});
    refresh();
  }

  String generate({int length = 20, bool symbols = true}) =>
      _core.call('password.generate', {'length': length, 'symbols': symbols})
          as String;
}
