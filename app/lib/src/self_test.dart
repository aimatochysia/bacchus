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

enum Stage { idle, page, strip, https, dark, scriptlets, done }

/// Dev builds add one scriptlet filter for example.com (see
/// tool/build_shields.sh), so the check runs on a light page. In other
/// builds the page has no scriptlets and the check is only informational.
const scriptletProbeUrl = 'https://example.com/?bacchus_scriptlet=1';

/// uBO scriptlets were registered and ran before the page's own scripts:
/// from the Shields status after the probe page loaded.
SelfTestResult checkScriptlets(Map<String, dynamic> status) {
  final inj = Map<String, dynamic>.from(
    status['injection'] as Map? ?? const {},
  );
  final ok =
      (inj['injected'] as num? ?? 0) > 0 && (inj['failed'] as num? ?? 0) == 0;
  return SelfTestResult(
    'Shields',
    'scriptlets_run',
    'Scriptlets run before page scripts (YouTube and anti-adblock fixes)',
    ok ? TestStatus.pass : (kDevBuild ? TestStatus.fail : TestStatus.info),
    '${status['scriptlets'] ?? 0} scriptlets; injected ${inj['injected'] ?? 0}, refused ${inj['failed'] ?? 0}, '
        'hosts registered ${inj['registered'] ?? 0}${(inj['lastError'] ?? '') == '' ? '' : ', last error: ${inj['lastError']}'}',
  );
}

const darkProbeUrl = 'https://example.com/?bacchus_dark=1';

/// Dark mode check from the extension's status ([BrowserController.darkStatus]):
/// the probe page must have Dark Reader running with its styles added.
SelfTestResult checkDark(Map<String, dynamic> status) {
  final pages = (status['pages'] as List? ?? const [])
      .map((e) => Map<String, dynamic>.from(e as Map))
      .where((p) => '${p['url']}'.contains('bacchus_dark=1'))
      .toList();
  final diag = status['diag'];
  if (status['connected'] != true) {
    return SelfTestResult(
      'Dark mode',
      'dark_page',
      'Dark mode darkens a page',
      TestStatus.fail,
      'extension not connected: ${status['error'] ?? ''}',
    );
  }
  if (pages.isEmpty) {
    return SelfTestResult(
      'Dark mode',
      'dark_page',
      'Dark mode darkens a page',
      TestStatus.fail,
      'the page never reported (content script not running?); enabled ${status['enabled']}, $diag',
    );
  }
  final p = pages.last;
  final styles = (p['styles'] as num?)?.toInt() ?? 0;
  final err = '${p['error'] ?? ''}';
  final ok = p['on'] == true && styles > 0 && err.isEmpty;
  return SelfTestResult(
    'Dark mode',
    'dark_page',
    'Dark mode darkens a page',
    ok ? TestStatus.pass : TestStatus.fail,
    'on ${p['on']}, $styles styles, background ${p['bg']}, asked ${p['asked']}/answered ${p['answered']}'
        '${err.isEmpty ? '' : ', error: $err'}; $diag',
  );
}

/// Drives the self-test in the real browser view and keeps a debug log:
/// 1. load the bundled test page and collect its in-engine results,
/// 2. check that its no-gesture popup was blocked and reported,
/// 3. check the tracking-tagged link it follows,
/// 4. load an http:// address and check it was upgraded,
/// 5. force dark mode on, load a page and check Dark Reader darkened it,
/// 6. load the scriptlet probe page and check a scriptlet ran there.
class SelfTestRun extends ChangeNotifier {
  SelfTestRun(
    this._browser, {
    this.appChecks,
    this.forceDark,
    this.waitReady,
    this.shieldsStatus,
  });

  /// Waits until blocking is ready (the engine compiles its lists on the
  /// first start), so the checks test it rather than the start-up.
  final Future<String> Function()? waitReady;

  /// Fresh status from the Shields extension.
  final Future<Map<String, dynamic>> Function()? shieldsStatus;
  bool _stageChecked = false;

  /// Turns dark mode on for every site during the dark check (true), then
  /// back to the user's settings (false).
  final Future<void> Function(bool on)? forceDark;

  /// Checks of the app's own state (encrypted store, settings), run first.
  final Future<List<SelfTestResult>> Function()? appChecks;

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
    // Live in the device log too, so a run that never finishes can be traced.
    if (kDevBuild) debugPrint('BACCHUS_LOG +${t}ms $msg');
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
    // The dark mode extension connects a moment after the engine starts.
    for (var i = 0; i < 10 && device['dark_connected'] == false; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      try {
        device = await _browser.deviceInfo();
      } on Object {
        break;
      }
    }
    _log('device $device');
    if (waitReady != null) _log(await waitReady!());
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
      final app = await appChecks?.call() ?? const <SelfTestResult>[];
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
    Future<void>.delayed(const Duration(milliseconds: 300), () async {
      final st = shieldsStatus;
      if (st != null) {
        final status = await st();
        final n = (status['beaconsBlocked'] as num?)?.toInt() ?? 0;
        final seen = (status['beaconProbe'] as List?)?.join('; ') ?? '';
        results.add(
          SelfTestResult(
            'Privacy settings',
            'beacon_blocked',
            'Tracking beacons to other sites blocked',
            // From the bundled data: test page Gecko may not hand the beacon
            // to extensions at all; only a beacon Shields saw and let through
            // is a failure.
            n > 0
                ? TestStatus.pass
                : (seen.isEmpty ? TestStatus.info : TestStatus.fail),
            n > 0
                ? '$n blocked'
                : seen.isEmpty
                ? 'not measurable here: the engine did not pass the test page\'s beacon to Shields'
                : 'the test beacon was not blocked (seen as $seen)',
          ),
        );
      }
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
    _stageChecked = false;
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

  Future<int> _darkEnabled() async {
    final start = DateTime.now();
    for (var i = 0; i < 20; i++) {
      final got = Completer<bool>();
      _browser.onDarkStatus = (st) {
        if (!got.isCompleted) got.complete(st['enabled'] == true);
      };
      try {
        await _browser.darkStatus();
        if (await got.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () => false,
        )) {
          break;
        }
      } on Object {
        break;
      } finally {
        _browser.onDarkStatus = null;
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return DateTime.now().difference(start).inMilliseconds;
  }

  void _advance() {
    switch (stage) {
      case Stage.page:
        _enter(Stage.strip);
      case Stage.strip:
        _enter(Stage.https);
        _browser.load(httpsProbeUrl);
      case Stage.https:
        if (forceDark == null) return _finish();
        _enter(Stage.dark);
        forceDark!(true).then((_) async {
          // The setting reaches the extension asynchronously: load the probe
          // page only once it reports dark mode on (at most 10 s).
          _log('dark: waited ${await _darkEnabled()} ms for the setting');
          if (stage == Stage.dark) _browser.load(darkProbeUrl);
        });
      case Stage.dark:
        forceDark?.call(false);
        if (shieldsStatus == null) return _finish();
        _enter(Stage.scriptlets);
        _browser.load(scriptletProbeUrl);
      case Stage.scriptlets:
        _finish();
      case Stage.idle:
      case Stage.done:
        break;
    }
  }

  void _onBrowser() {
    final pageStopped = _wasLoading && !_browser.loading;
    _wasLoading = _browser.loading;
    if (!pageStopped || _stageChecked) return;
    final host = Uri.tryParse(_browser.url)?.host ?? '';
    if (!host.endsWith('example.com')) return;
    switch (stage) {
      case Stage.strip:
        _stageChecked = true;
        results.add(checkStripped(_browser.url));
        _advance();
      case Stage.https:
        _stageChecked = true;
        results.add(checkHttpsUpgrade(_browser.url));
        _advance();
      case Stage.dark:
        if (!_browser.url.contains('bacchus_dark=1')) return;
        _stageChecked = true;
        // Give Dark Reader time to add its styles, then ask what it did.
        Future<void>.delayed(const Duration(seconds: 3), () {
          if (stage != Stage.dark) return;
          _browser.onDarkStatus = (st) {
            if (stage != Stage.dark) return;
            _browser.onDarkStatus = null;
            _log('dark status $st');
            results.add(checkDark(st));
            _advance();
          };
          _browser.darkStatus();
        });
      case Stage.scriptlets:
        if (!_browser.url.contains('bacchus_scriptlet=1')) return;
        _stageChecked = true;
        Future<void>.delayed(const Duration(seconds: 2), () async {
          if (stage != Stage.scriptlets) return;
          final st = await shieldsStatus!();
          if (stage != Stage.scriptlets) return;
          _log('shields status $st');
          results.add(checkScriptlets(st));
          _advance();
        });
      case Stage.page:
      case Stage.idle:
      case Stage.done:
        break;
    }
  }

  void _finish() {
    _browser.removeListener(_onBrowser);
    _browser.onDarkStatus = null;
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
