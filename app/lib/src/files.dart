// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart';

const _files = MethodChannel('bacchus/files');

/// Saves text through the system file picker (Android). Returns false if the
/// user cancelled.
Future<bool> saveTextFile(
  String name,
  String text, {
  String mime = 'text/plain',
}) async =>
    await _files.invokeMethod<bool>('saveText', {
      'name': name,
      'text': text,
      'mime': mime,
    }) ??
    false;

/// Lets the user pick a file and returns its text, or null if cancelled.
Future<String?> openTextFile({String mime = '*/*'}) =>
    _files.invokeMethod<String>('openText', {'mime': mime});
