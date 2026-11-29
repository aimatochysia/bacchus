// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';

import 'app_settings.dart';
import 'files.dart' as files;

/// The new tab page pictures: one for normal tabs and, if chosen, one for
/// private tabs. The files live in app storage (not the encrypted store),
/// so Burn leaves them; only "Remove" deletes them.
class Backgrounds extends ChangeNotifier {
  Backgrounds(
    this._settings, {
    Future<String?> Function(String slot)? find,
    Future<String?> Function(String slot)? pick,
    Future<void> Function(String slot)? remove,
  }) : _find = find ?? files.backgroundPath,
       _pick = pick ?? files.pickBackground,
       _remove = remove ?? files.removeBackground;

  final AppSettings _settings;
  final Future<String?> Function(String slot) _find;
  final Future<String?> Function(String slot) _pick;
  final Future<void> Function(String slot) _remove;

  final Map<String, String> _paths = {};

  /// Looks for the saved pictures (once at start).
  Future<void> load() async {
    for (final slot in const ['normal', 'private']) {
      final p = await _find(slot);
      if (p != null) {
        _paths[slot] = p;
      } else {
        _paths.remove(slot);
      }
    }
    notifyListeners();
  }

  /// The saved picture of [slot], whether or not it is switched on.
  String? saved(String slot) => _paths[slot];

  /// What the new tab page of a normal or [private] tab shows, or null.
  String? forTab({required bool private}) {
    if (!private) return _settings.background ? _paths['normal'] : null;
    return switch (_settings.privateBackground) {
      'same' => _settings.background ? _paths['normal'] : null,
      'own' => _paths['private'],
      _ => null,
    };
  }

  /// Lets the user pick a picture for [slot]. True when one was saved; a
  /// cancelled pick changes nothing. Errors are thrown on.
  Future<bool> pick(String slot) async {
    final p = await _pick(slot);
    if (p == null) return false;
    _paths[slot] = p;
    if (slot == 'normal') {
      _settings.background = true;
    } else {
      _settings.privateBackground = 'own';
    }
    _settings.backgroundChanged();
    notifyListeners();
    return true;
  }

  /// Deletes the picture of [slot] and turns it off.
  Future<void> remove(String slot) async {
    await _remove(slot);
    _paths.remove(slot);
    if (slot == 'normal') {
      _settings.background = false;
    } else if (_settings.privateBackground == 'own') {
      _settings.privateBackground = 'none';
    }
    _settings.backgroundChanged();
    notifyListeners();
  }
}
