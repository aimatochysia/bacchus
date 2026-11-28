// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_settings.dart';
import 'browser_controller.dart';
import 'safety.dart';

enum DownloadState { downloading, ready, saved, failed, discarded }

/// Result of the optional VirusTotal hash lookup.
class VtResult {
  VtResult(
    this.known,
    this.malicious,
    this.suspicious,
    this.engines, {
    this.error,
  });
  final bool known;
  final int malicious;
  final int suspicious;
  final int engines;
  final String? error;

  String get summary {
    if (error != null) return 'VirusTotal: $error';
    if (!known) return 'VirusTotal has never seen this file.';
    return 'VirusTotal: $malicious of $engines engines flag it as malicious'
        '${suspicious > 0 ? ', $suspicious as suspicious' : ''}.';
  }

  bool get bad => malicious > 0;

  /// Parses a `GET /api/v3/files/{sha256}` response.
  static VtResult parse(int status, String body) {
    if (status == 404) return VtResult(false, 0, 0, 0);
    if (status == 401) {
      return VtResult(false, 0, 0, 0, error: 'API key rejected');
    }
    if (status == 429) {
      return VtResult(false, 0, 0, 0, error: 'rate limit reached, try later');
    }
    if (status != 200) return VtResult(false, 0, 0, 0, error: 'HTTP $status');
    try {
      final stats =
          (jsonDecode(body) as Map)['data']['attributes']['last_analysis_stats']
              as Map;
      int n(String k) => (stats[k] as num?)?.toInt() ?? 0;
      final engines = stats.values.whereType<num>().fold<int>(
        0,
        (a, b) => a + b.toInt(),
      );
      return VtResult(true, n('malicious'), n('suspicious'), engines);
    } on Object {
      return VtResult(false, 0, 0, 0, error: 'unreadable response');
    }
  }
}

class Download {
  Download(
    this.id,
    this.name,
    this.mime,
    this.url,
    this.size, {
    required this.private,
  });
  final int id;
  final String name;
  final String mime;
  final String url;
  final int size; // -1 when unknown
  final bool private;
  int bytes = 0;
  String? sha256;
  String? path;
  String? error;
  DownloadState state = DownloadState.downloading;

  /// Name/type warnings (see [fileWarningText]).
  List<String> warnings = const [];

  /// The download URL is on a malware list.
  Verdict? urlVerdict;

  /// The file's hash is a known malware sample.
  bool knownMalware = false;
  VtResult? vt;
  bool vtRunning = false;

  bool get dangerous =>
      knownMalware || urlVerdict != null || (vt?.bad ?? false);
}

/// Tracks downloads reported by the engine and runs the safety checks.
class DownloadsController extends ChangeNotifier {
  DownloadsController(this._browser, this._safety, this._settings) {
    _browser.onDownload = _onEvent;
  }

  final BrowserController _browser;
  final Safety _safety;
  final AppSettings _settings;
  final List<Download> items = [];

  /// Called when a download has finished and its checks ran.
  void Function(Download d)? onReady;

  Download? byId(int id) => items.where((d) => d.id == id).firstOrNull;

  void _onEvent(String event, Map<String, dynamic> m) {
    final id = m['id'] as int;
    switch (event) {
      case 'onDownloadStart':
        final d = Download(
          id,
          m['name'] as String,
          m['mime'] as String? ?? '',
          m['url'] as String? ?? '',
          (m['size'] as num?)?.toInt() ?? -1,
          private: m['private'] == true,
        );
        d.warnings = _safety.assessFile(d.name, d.mime);
        d.urlVerdict = _safety.checkUrl(d.url);
        items.insert(0, d);
      case 'onDownloadProgress':
        byId(id)?.bytes = (m['bytes'] as num).toInt();
      case 'onDownloadDone':
        final d = byId(id);
        if (d == null) return;
        d
          ..bytes = (m['bytes'] as num).toInt()
          ..sha256 = m['sha256'] as String
          ..path = m['path'] as String
          ..state = DownloadState.ready
          ..knownMalware = _safety.isMalwareHash(m['sha256'] as String);
        if (_settings.virusTotal) checkVirusTotal(d);
        onReady?.call(d);
      case 'onDownloadFailed':
        final d = byId(id);
        if (d == null) return;
        d
          ..state = DownloadState.failed
          ..error = m['error'] as String?;
    }
    notifyListeners();
  }

  Future<void> checkVirusTotal(Download d) async {
    final sha = d.sha256;
    if (sha == null || _settings.virusTotalKey.isEmpty) return;
    d.vtRunning = true;
    notifyListeners();
    try {
      final r = await _browser.fetch(
        'https://www.virustotal.com/api/v3/files/$sha',
        headers: {'x-apikey': _settings.virusTotalKey},
        maxBytes: 4 * 1024 * 1024,
      );
      d.vt = VtResult.parse(r.status, r.body);
    } on Object catch (e) {
      d.vt = VtResult(false, 0, 0, 0, error: '$e');
    } finally {
      d.vtRunning = false;
      notifyListeners();
    }
  }

  /// Asks where to save, copies the file there, then drops the cached copy.
  Future<bool> save(Download d) async {
    final path = d.path;
    if (path == null || d.state != DownloadState.ready) return false;
    final ok =
        await const MethodChannel('bacchus/files').invokeMethod<bool>(
          'saveFile',
          {'path': path, 'name': d.name, 'mime': d.mime},
        ) ??
        false;
    if (ok) {
      d.state = DownloadState.saved;
      await _browser.downloadDiscard(d.id);
      notifyListeners();
    }
    return ok;
  }

  Future<void> discard(Download d) async {
    if (d.state == DownloadState.downloading) {
      await _browser.downloadCancel(d.id);
    } else {
      await _browser.downloadDiscard(d.id);
    }
    d.state = DownloadState.discarded;
    notifyListeners();
  }

  void clearFinished() {
    items.removeWhere(
      (d) =>
          d.state != DownloadState.downloading &&
          d.state != DownloadState.ready,
    );
    notifyListeners();
  }

  /// Deletes every download's cached file and forgets the list (burn).
  Future<void> clearAll() async {
    for (final d in items.where(
      (d) =>
          d.state == DownloadState.ready ||
          d.state == DownloadState.downloading,
    )) {
      await discard(d);
    }
    items.clear();
    notifyListeners();
  }

  /// Drops cached files of private-tab downloads (when private tabs close).
  Future<void> discardPrivate() async {
    if (!items.any((d) => d.private)) return;
    for (final d
        in items
            .where((d) => d.private && d.state == DownloadState.ready)
            .toList()) {
      await discard(d);
    }
    items.removeWhere((d) => d.private);
    notifyListeners();
  }
}
