// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

typedef _CallC = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _FreeC = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

class CoreError implements Exception {
  CoreError(this.method, this.message);
  final String method;
  final String message;
  @override
  String toString() => 'CoreError($method): $message';
}

/// The Rust core (`libbacchus_core.so`), reached through its single JSON
/// dispatcher `bacchus_call` (core/bacchus-core/src/lib.rs).
class NativeCore {
  NativeCore._(DynamicLibrary lib, this._path)
    : _call = lib.lookupFunction<_CallC, _CallC>('bacchus_call'),
      _free = lib.lookupFunction<_FreeC, _FreeDart>('bacchus_free');

  final _CallC _call;
  final _FreeDart _free;
  final String _path;

  static NativeCore? _instance;

  /// Loads the library bundled in the APK, or [path] (host tests).
  static NativeCore load({String? path}) => _instance ??= NativeCore._(
    DynamicLibrary.open(path ?? 'libbacchus_core.so'),
    path ?? 'libbacchus_core.so',
  );

  /// Like [call], on a background isolate: for slow calls (Argon2 when
  /// unlocking the vault) so the UI keeps running. The core's state is
  /// process-wide, so both see the same vault and store.
  Future<Object?> callAsync(
    String method, [
    Map<String, Object?> args = const {},
  ]) {
    final path = _path;
    return Isolate.run(
      () => NativeCore._(DynamicLibrary.open(path), path).call(method, args),
    );
  }

  /// Calls [method] with JSON-encodable [args]; returns the decoded `ok` value
  /// or throws [CoreError].
  Object? call(String method, [Map<String, Object?> args = const {}]) {
    final m = method.toNativeUtf8();
    final a = jsonEncode(args).toNativeUtf8();
    try {
      final out = _call(m, a);
      final text = out.toDartString();
      _free(out);
      final decoded = jsonDecode(text) as Map<String, dynamic>;
      if (decoded.containsKey('err')) {
        throw CoreError(method, '${decoded['err']}');
      }
      return decoded['ok'];
    } finally {
      calloc.free(m);
      calloc.free(a);
    }
  }
}
