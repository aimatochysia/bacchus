// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'browser_controller.dart';

/// True in CI dev builds (`--dart-define=BACCHUS_DEV=true`), which also put
/// the self-test in the main menu. Every build has it in Settings → About.
const bool kDevBuild = bool.fromEnvironment('BACCHUS_DEV');

enum TestStatus { pass, fail, info }

class SelfTestResult {
  const SelfTestResult(
    this.group,
    this.id,
    this.name,
    this.status,
    this.detail,
  );
  final String group;
  final String id;
  final String name;
  final TestStatus status;
  final String detail;

  static SelfTestResult fromJson(Map<String, dynamic> j) => SelfTestResult(
    j['group'] as String? ?? 'Other',
    j['id'] as String? ?? '?',
    j['name'] as String? ?? '?',
    TestStatus.values.firstWhere(
      (s) => s.name == j['status'],
      orElse: () => TestStatus.info,
    ),
    j['detail']?.toString() ?? '',
  );
}

/// What the test page reports: results plus its own log lines.
class PageReport {
  PageReport(this.results, this.log);
  final List<SelfTestResult> results;
  final List<String> log;
}

PageReport? parsePageReport(String json) {
  try {
    final m = Map<String, dynamic>.from(jsonDecode(json) as Map);
    final results = (m['results'] as List? ?? const [])
        .map(
          (e) => SelfTestResult.fromJson(Map<String, dynamic>.from(e as Map)),
        )
        .toList();
    final log = (m['log'] as List? ?? const [])
        .map((e) => e.toString())
        .toList();
    return PageReport(results, log);
  } on Object {
    return null;
  }
}

const _nav = 'Navigation';

/// The test page follows a link carrying tracking tags. Passes when the tags
/// are gone and the harmless `keep` parameter survived.
SelfTestResult checkStripped(String arrivedUrl) {
  final q = Uri.tryParse(arrivedUrl)?.queryParameters ?? const {};
  final leftover = [
    'fbclid',
    'gclid',
    'utm_source',
    'mc_eid',
  ].where(q.containsKey).toList();
  final ok = leftover.isEmpty && q['keep'] == '1';
  return SelfTestResult(
    _nav,
    'strip',
    'Tracking tags removed from links',
    ok ? TestStatus.pass : TestStatus.fail,
    ok
        ? 'arrived at $arrivedUrl'
        : 'left: ${leftover.isEmpty ? '(keep=1 lost)' : leftover.join(', ')} → $arrivedUrl',
  );
}

const httpsProbeUrl = 'http://example.com/';

/// Loading an http:// address must end on https:// (HTTPS-Only mode).
SelfTestResult checkHttpsUpgrade(String arrivedUrl) {
  final ok = arrivedUrl.startsWith('https://');
  return SelfTestResult(
    _nav,
    'https',
    'http:// upgraded to https://',
    ok ? TestStatus.pass : TestStatus.fail,
    'arrived at $arrivedUrl',
  );
}

/// Pages that verify what a page can't check from inside.
const externalChecks = <(String, String)>[
  ('Encrypted DNS (should say you use Quad9)', 'https://on.quad9.net/'),
  (
    'Encrypted Client Hello (look for sni=encrypted)',
    'https://crypto.cloudflare.com/cdn-cgi/trace',
  ),
  ('WebRTC leaks', 'https://browserleaks.com/webrtc'),
  ('Fingerprint uniqueness', 'https://coveryourtracks.eff.org/'),
  ('Ad blocking score', 'https://d3ward.github.io/toolz/adblock'),
];

enum Stage { idle, page, strip, https, done }

/// Drives the self-test in the real browser view and keeps a debug log:
/// 1. load the bundled test page and collect its in-engine results,
/// 2. check that its no-gesture popup was blocked and reported,
/// 3. check the tracking-tagged link it follows,
/// 4. load an http:// address and check it was upgraded.
class SelfTestRun extends ChangeNotifier {
  SelfTestRun(this._browser, {this.appChecks});

  /// Checks of the app's own state (encrypted store, settings), run first.
  final List<SelfTestResult> Function()? appChecks;

  final BrowserController _browser;
  final List<SelfTestResult> results = [];
  final List<String> log = [];
  Map<String, Object?> device = const {};
  Stage stage = Stage.idle;
  DateTime? _startedAt;
  bool _wasLoading = false;
  bool _sawPopup = false;
  Timer? _timeout;

  bool get running => stage != Stage.idle && stage != Stage.done;
  bool get done => stage == Stage.done;
  int count(TestStatus s) => results.where((r) => r.status == s).length;

  void _log(String msg) {
    final t = _startedAt == null
        ? 0
        : DateTime.now().difference(_startedAt!).inMilliseconds;
    log.add('+${t}ms $msg');
  }

  Future<void> start() async {
    results.clear();
    log.clear();
    _sawPopup = false;
    _startedAt = DateTime.now();
    _log('self-test started ${_startedAt!.toUtc().toIso8601String()}');
    try {
      device = await _browser.deviceInfo();
    } on Object catch (e) {
      device = {'error': '$e'};
    }
    _log('device $device');
    if (device.containsKey('dark_connected')) {
      final ok = device['dark_connected'] == true;
      final err = '${device['dark_error'] ?? ''}';
      results.add(
        SelfTestResult(
          'Dark mode',
          'dark_ext',
          'Dark mode extension running',
          ok ? TestStatus.pass : TestStatus.fail,
          ok ? 'connected to the app' : (err.isEmpty ? 'not connected' : err),
        ),
      );
    }
    try {
      final app = appChecks?.call() ?? const [];
      results.addAll(app);
      for (final r in app) {
        _log('app ${r.id} ${r.status.name} ${r.detail}');
      }
    } on Object catch (e) {
      results.add(
        SelfTestResult(
          'App',
          'app_checks',
          'App checks ran',
          TestStatus.fail,
          '$e',
        ),
      );
    }
    _browser.onSelfTestReport = _onReport;
    _browser.onEvent = (e, a) {
      if (e != 'onProgress') _log('engine $e ${_short(a)}');
    };
    _browser.removeListener(_onBrowser);
    _browser.addListener(_onBrowser);
    final html = await rootBundle.loadString('assets/selftest.html');
    final dataUrl = Uri.dataFromString(
      html,
      mimeType: 'text/html',
      encoding: utf8,
      base64: true,
    );
    _enter(Stage.page);
    await _browser.load(dataUrl.toString());
  }

  /// Called by the screen for popups while the test runs (no chip is shown).
  void popupBlocked(PopupRequest req) {
    _log('popup reported: ${req.target} from ${_short(req.opener)}');
    if (req.target.contains('bacchus_popup=1')) _sawPopup = true;
  }

  static String _short(Object? o) {
    final s = '$o';
    return s.length > 160 ? '${s.substring(0, 157)}...' : s;
  }

  void _onReport(String json) {
    if (stage != Stage.page) return;
    final report = parsePageReport(json);
    if (report == null) {
      results.add(
        const SelfTestResult(
          'Self-test',
          'report',
          'Test page report readable',
          TestStatus.fail,
          'could not parse the page report (see log)',
        ),
      );
      _log('bad report: ${_short(json)}');
    } else {
      results.addAll(report.results);
      log.addAll(report.log.map((l) => 'page $l'));
    }
    // The popup was opened just before the report; give the engine a moment.
    Future<void>.delayed(const Duration(milliseconds: 300), () {
      results.add(
        SelfTestResult(
          'Popups',
          'popup_app',
          'Popup blocked and reported to Bacchus',
          _sawPopup ? TestStatus.pass : TestStatus.fail,
          _sawPopup ? 'blocked, chip would show' : 'no popup report received',
        ),
      );
      _advance();
    });
  }

  void _enter(Stage s) {
    stage = s;
    _log('stage ${s.name}');
    _timeout?.cancel();
    if (running) {
      _timeout = Timer(const Duration(seconds: 90), () {
        results.add(
          SelfTestResult(
            'Self-test',
            'timeout_${s.name}',
            'Step "${s.name}" finished',
            TestStatus.fail,
            'timed out after 90 s (offline?)',
          ),
        );
        _advance();
      });
    }
    notifyListeners();
  }

  void _advance() {
    switch (stage) {
      case Stage.page:
        _enter(Stage.strip);
      case Stage.strip:
        _enter(Stage.https);
        _browser.load(httpsProbeUrl);
      case Stage.https:
        _finish();
      case Stage.idle:
      case Stage.done:
        break;
    }
  }

  void _onBrowser() {
    final pageStopped = _wasLoading && !_browser.loading;
    _wasLoading = _browser.loading;
    if (!pageStopped || !_browser.url.contains('example.com')) return;
    switch (stage) {
      case Stage.strip:
        results.add(checkStripped(_browser.url));
        _advance();
      case Stage.https:
        results.add(checkHttpsUpgrade(_browser.url));
        _advance();
      case Stage.page:
      case Stage.idle:
      case Stage.done:
        break;
    }
  }

  void _finish() {
    _browser.removeListener(_onBrowser);
    _browser.onSelfTestReport = null;
    _browser.onEvent = null;
    _log(
      'finished: ${count(TestStatus.pass)} pass, ${count(TestStatus.fail)} fail, ${count(TestStatus.info)} info',
    );
    _enter(Stage.done);
  }

  /// Plain-text report to copy or save and send back.
  String report() {
    final b = StringBuffer()
      ..writeln('Bacchus self-test report')
      ..writeln('started: ${_startedAt?.toUtc().toIso8601String()}')
      ..writeln('device: $device')
      ..writeln(
        'summary: ${count(TestStatus.pass)} pass, ${count(TestStatus.fail)} fail, ${count(TestStatus.info)} info',
      )
      ..writeln();
    String? group;
    for (final r in results) {
      if (r.group != group) {
        group = r.group;
        b.writeln('== $group ==');
      }
      b.writeln(
        '[${r.status.name.toUpperCase()}] ${r.name} (${r.id}): ${r.detail}',
      );
    }
    b
      ..writeln()
      ..writeln('== Debug log ==');
    log.forEach(b.writeln);
    return b.toString();
  }

  @override
  void dispose() {
    _timeout?.cancel();
    _browser.removeListener(_onBrowser);
    super.dispose();
  }
}
