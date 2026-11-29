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

/// Picks a picture with the system photo picker (no storage permission) and
/// keeps a scaled-down copy in app storage for [slot] ("normal" or
/// "private"). Returns its path, or null if the user cancelled.
Future<String?> pickBackground(String slot) =>
    _files.invokeMethod<String>('pickBackground', {'slot': slot});

/// The saved picture for [slot], or null when there is none.
Future<String?> backgroundPath(String slot) async {
  try {
    return await _files.invokeMethod<String>('backgroundPath', {'slot': slot});
  } on Object {
    return null;
  }
}

/// Deletes the saved picture for [slot].
Future<void> removeBackground(String slot) async {
  try {
    await _files.invokeMethod('removeBackground', {'slot': slot});
  } on Object {
    // Nothing saved.
  }
}
