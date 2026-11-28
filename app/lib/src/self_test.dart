// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'browser_controller.dart';

/// True in CI dev builds (`--dart-define=BACCHUS_DEV=true`). The self-test is
/// only offered there.
const bool kDevBuild = bool.fromEnvironment('BACCHUS_DEV');

const selfTestTitlePrefix = 'BACCHUS_SELFTEST:';

enum TestStatus { pass, fail, info }

class SelfTestResult {
  const SelfTestResult(this.id, this.name, this.status, this.detail);
  final String id;
  final String name;
  final TestStatus status;
  final String detail;

  static SelfTestResult fromJson(Map<String, dynamic> j) => SelfTestResult(
    j['id'] as String,
    j['name'] as String,
    TestStatus.values.firstWhere(
      (s) => s.name == j['status'],
      orElse: () => TestStatus.info,
    ),
    j['detail'] as String? ?? '',
  );
}

/// Parses the results the test page reports through its title.
List<SelfTestResult>? parseSelfTestTitle(String title) {
  if (!title.startsWith(selfTestTitlePrefix)) return null;
  try {
    final list =
        jsonDecode(title.substring(selfTestTitlePrefix.length)) as List;
    return list
        .map(
          (e) => SelfTestResult.fromJson(Map<String, dynamic>.from(e as Map)),
        )
        .toList();
  } on FormatException {
    return null;
  }
}

const stripProbeUrl =
    'https://example.com/?fbclid=bacchus&gclid=bacchus&utm_source=bacchus&keep=1';
const httpsProbeUrl = 'http://example.com/';

/// The test page follows a link carrying tracking tags. Passes when the tags
/// are gone and the harmless `keep` parameter survived.
SelfTestResult checkStripped(String arrivedUrl) {
  final q = Uri.tryParse(arrivedUrl)?.queryParameters ?? const {};
  final leftover = [
    'fbclid',
    'gclid',
    'utm_source',
  ].where(q.containsKey).toList();
  final ok = leftover.isEmpty && q['keep'] == '1';
  return SelfTestResult(
    'strip',
    'Tracking tags removed from links',
    ok ? TestStatus.pass : TestStatus.fail,
    ok
        ? 'arrived at $arrivedUrl'
        : 'still has ${leftover.join(', ')}: $arrivedUrl',
  );
}

/// Loading an http:// address must end on https:// (HTTPS-Only mode).
SelfTestResult checkHttpsUpgrade(String arrivedUrl) {
  final ok = arrivedUrl.startsWith('https://');
  return SelfTestResult(
    'https',
    'HTTP upgraded to HTTPS',
    ok ? TestStatus.pass : TestStatus.fail,
    'arrived at $arrivedUrl',
  );
}

/// Pages that verify things the app can't check from inside a page.
const externalChecks = <(String, String)>[
  ('Encrypted DNS (Quad9)', 'https://on.quad9.net/'),
  (
    'Encrypted Client Hello (look for sni=encrypted)',
    'https://crypto.cloudflare.com/cdn-cgi/trace',
  ),
  ('WebRTC leaks', 'https://browserleaks.com/webrtc'),
  ('Fingerprint uniqueness', 'https://coveryourtracks.eff.org/'),
];

enum _Stage { idle, page, strip, https, done }

/// Drives the self-test in the real browser view:
/// 1. load the bundled test page and collect its in-engine results,
/// 2. check the tracking-tagged link it follows,
/// 3. load an http:// address and check it was upgraded.
class SelfTestRun extends ChangeNotifier {
  SelfTestRun(this._browser);

  final BrowserController _browser;
  final List<SelfTestResult> results = [];
  _Stage _stage = _Stage.idle;
  bool _wasLoading = false;
  Timer? _timeout;

  bool get running => _stage != _Stage.idle && _stage != _Stage.done;
  bool get done => _stage == _Stage.done;
  int get passed => results.where((r) => r.status == TestStatus.pass).length;
  int get failed => results.where((r) => r.status == TestStatus.fail).length;

  Future<void> start() async {
    results.clear();
    final html = await rootBundle.loadString('assets/selftest.html');
    final dataUrl = Uri.dataFromString(
      html,
      mimeType: 'text/html',
      encoding: utf8,
      base64: true,
    );
    _browser.removeListener(_onBrowser);
    _browser.addListener(_onBrowser);
    _enter(_Stage.page);
    await _browser.load(dataUrl.toString());
  }

  void _enter(_Stage stage) {
    _stage = stage;
    _timeout?.cancel();
    if (running) {
      _timeout = Timer(const Duration(seconds: 30), () {
        results.add(
          SelfTestResult(
            'timeout_${stage.name}',
            'Step "${stage.name}" finished',
            TestStatus.fail,
            'timed out after 30 s (offline?)',
          ),
        );
        _advance();
      });
    }
    notifyListeners();
  }

  void _advance() {
    switch (_stage) {
      case _Stage.page:
        _enter(_Stage.strip);
      case _Stage.strip:
        _enter(_Stage.https);
        _browser.load(httpsProbeUrl);
      case _Stage.https:
        _finish();
      case _Stage.idle:
      case _Stage.done:
        break;
    }
  }

  void _onBrowser() {
    final pageStopped = _wasLoading && !_browser.loading;
    _wasLoading = _browser.loading;
    switch (_stage) {
      case _Stage.page:
        final parsed = parseSelfTestTitle(_browser.title);
        if (parsed != null) {
          results.addAll(parsed);
          _advance();
        }
      case _Stage.strip:
        if (pageStopped && _browser.url.contains('example.com')) {
          results.add(checkStripped(_browser.url));
          _advance();
        }
      case _Stage.https:
        if (pageStopped && _browser.url.contains('example.com')) {
          results.add(checkHttpsUpgrade(_browser.url));
          _advance();
        }
      case _Stage.idle:
      case _Stage.done:
        break;
    }
  }

  void _finish() {
    _browser.removeListener(_onBrowser);
    _enter(_Stage.done);
  }

  @override
  void dispose() {
    _timeout?.cancel();
    _browser.removeListener(_onBrowser);
    super.dispose();
  }
}
