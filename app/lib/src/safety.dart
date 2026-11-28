// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'core/native.dart';

/// A list match for a page or download.
class Verdict {
  Verdict(this.threat, this.list, this.matched);
  final String threat; // 'malware' or 'phishing'
  final String list;
  final String matched;

  static Verdict? fromJson(Object? j) {
    if (j is! Map) return null;
    return Verdict(
      j['threat'] as String,
      j['list'] as String,
      j['matched'] as String,
    );
  }

  String get listName => switch (list) {
    'urlhaus' => 'URLhaus (abuse.ch)',
    'phishing' => 'Phishing Army',
    'malwarebazaar' => 'MalwareBazaar (abuse.ch)',
    _ => list,
  };
}

/// One downloadable list. Whole lists are fetched, so nothing about what the
/// user visits or downloads is ever sent (docs/PLAN.md 3.7, 3.8).
class SafetyList {
  const SafetyList(this.name, this.label, this.url);
  final String name;
  final String label;
  final String url;
}

const safetyLists = [
  SafetyList(
    'urlhaus',
    'URLhaus malware URLs',
    'https://urlhaus.abuse.ch/downloads/text_online/',
  ),
  SafetyList(
    'phishing',
    'Phishing Army domains',
    'https://phishing.army/download/phishing_army_blocklist.txt',
  ),
  SafetyList(
    'malwarebazaar',
    'MalwareBazaar malware hashes',
    'https://bazaar.abuse.ch/export/txt/sha256/recent/',
  ),
];

typedef Fetcher = Future<({int status, String body})> Function(String url);

/// Local phishing/malware lists in the Rust core.
class Safety extends ChangeNotifier {
  Safety(this._core);
  final NativeCore? _core;

  Map<String, int> counts = const {};
  final Map<String, String> lastError = {};
  bool updating = false;

  /// Hosts the user chose to visit anyway this session.
  final Set<String> _bypass = {};

  bool get available => _core != null;

  static Future<Safety> openOnDevice() async {
    try {
      final dir = await const MethodChannel('bacchus/keys')
          .invokeMethod<String>('filesDir');
      final core = NativeCore.load();
      final s = Safety(core);
      s._setCounts(core.call('lists.load', {'dir': '$dir/lists'}));
      return s;
    } on Object {
      return Safety(null);
    }
  }

  /// Loads lists from [dir] with an explicit core (host tests).
  static Safety openWith(NativeCore core, String dir) {
    final s = Safety(core);
    s._setCounts(core.call('lists.load', {'dir': dir}));
    return s;
  }

  void _setCounts(Object? c) {
    if (c is Map) counts = c.map((k, v) => MapEntry(k as String, v as int));
    notifyListeners();
  }

  int get total => counts.values.fold(0, (a, b) => a + b);

  Verdict? checkUrl(String url) {
    final core = _core;
    if (core == null) return null;
    final host = Uri.tryParse(url)?.host ?? '';
    if (_bypass.contains(host)) return null;
    try {
      return Verdict.fromJson(core.call('lists.check_url', {'url': url}));
    } on Object {
      return null;
    }
  }

  bool isMalwareHash(String sha256) {
    try {
      return _core?.call('lists.check_hash', {'sha256': sha256}) == true;
    } on Object {
      return false;
    }
  }

  /// Warnings from the file name and type alone (`executable`,
  /// `double_extension`, `type_mismatch`, `archive`).
  List<String> assessFile(String name, String mime) {
    try {
      return ((_core?.call('files.assess', {'name': name, 'mime': mime})
                  as List?) ??
              const [])
          .cast<String>();
    } on Object {
      return const [];
    }
  }

  void allowHost(String host) => _bypass.add(host);

  /// Downloads every list. Returns how many updated.
  Future<int> update(Fetcher fetch) async {
    final core = _core;
    if (core == null || updating) return 0;
    updating = true;
    notifyListeners();
    var ok = 0;
    try {
      for (final l in safetyLists) {
        try {
          final r = await fetch(l.url);
          if (r.status != 200) throw 'HTTP ${r.status}';
          if (r.body.trim().isEmpty) throw 'empty list';
          _setCounts(
            core.call('lists.update', {'name': l.name, 'text': r.body}),
          );
          lastError.remove(l.name);
          ok++;
        } on Object catch (e) {
          lastError[l.name] = '$e';
        }
      }
    } finally {
      updating = false;
      notifyListeners();
    }
    return ok;
  }
}

/// Readable text for a file warning from [Safety.assessFile].
String fileWarningText(String w) => switch (w) {
  'executable' => 'This is an app or program. It can run code on your device.',
  'double_extension' =>
    'The name hides its real type (like "invoice.pdf.exe").',
  'type_mismatch' => "The server's file type doesn't match the name.",
  'archive' => "An archive: the files inside weren't checked.",
  _ => w,
};
