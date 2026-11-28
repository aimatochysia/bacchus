import 'dart:io';

import 'package:bacchus/src/app_settings.dart';
import 'package:bacchus/src/browser_controller.dart';
import 'package:bacchus/src/core/native.dart';
import 'package:bacchus/src/downloads.dart';
import 'package:bacchus/src/safety.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final lib = File('../core/target/release/libbacchus_core.so');
  final skip = lib.existsSync() || Platform.environment['CI'] == 'true'
      ? false
      : 'host libbacchus_core.so not built';

  test('VirusTotal response parsing', () {
    final ok = VtResult.parse(
      200,
      '{"data":{"attributes":{"last_analysis_stats":{"malicious":3,"suspicious":1,"undetected":60,"harmless":0}}}}',
    );
    expect((ok.known, ok.malicious, ok.engines, ok.bad), (true, 3, 64, true));
    expect(VtResult.parse(404, '').known, isFalse);
    expect(VtResult.parse(401, '').error, contains('key'));
    expect(VtResult.parse(200, 'garbage').error, isNotNull);
  });

  test('lists, page checks and download flow', () async {
    final core = NativeCore.load(path: lib.absolute.path);
    final dir = Directory.systemTemp.createTempSync('bacchus-lists');
    addTearDown(() => dir.deleteSync(recursive: true));
    final safety = Safety.openWith(core, dir.path);
    final bad = 'f' * 64;
    final fetched = <String>[];
    final n = await safety.update((url) async {
      fetched.add(url);
      if (url.contains('phishing')) {
        return (status: 200, body: 'evil.example\n');
      }
      if (url.contains('bazaar')) return (status: 200, body: '# x\n$bad\n');
      return (status: 503, body: '');
    });
    expect(n, 2);
    expect(fetched.length, 3);
    expect(safety.lastError['urlhaus'], 'HTTP 503');
    expect(safety.checkUrl('https://login.evil.example/')?.threat, 'phishing');
    safety.allowHost('login.evil.example');
    expect(safety.checkUrl('https://login.evil.example/'), isNull);
    expect(safety.isMalwareHash(bad), isTrue);
    expect(safety.assessFile('x.apk', ''), ['executable']);

    // Download events from the engine run the checks.
    const ch = MethodChannel('bacchus/browser');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(ch, (c) async {
      calls.add(c.method);
      return null;
    });
    final browser = BrowserController(channel: ch);
    final downloads = DownloadsController(browser, safety, AppSettings());
    Download? ready;
    downloads.onReady = (d) => ready = d;
    Future<void> send(String m, Map<String, Object?> a) =>
        messenger.handlePlatformMessage(
          ch.name,
          ch.codec.encodeMethodCall(MethodCall(m, a)),
          (_) {},
        );
    await send('onDownloadStart', {
      'id': 1,
      'tab': 1,
      'private': true,
      'name': 'Invoice.pdf.exe',
      'mime': 'application/octet-stream',
      'url': 'https://dl.evil.example/i.exe',
      'size': 10,
    });
    await send('onDownloadDone', {
      'id': 1,
      'bytes': 10,
      'sha256': bad,
      'path': '/x/1.part',
    });
    expect(ready, isNotNull);
    expect(ready!.knownMalware, isTrue);
    expect(ready!.warnings, ['executable', 'double_extension']);
    expect(ready!.urlVerdict?.threat, 'phishing');
    expect(ready!.dangerous, isTrue);
    await downloads.discardPrivate();
    expect(calls, contains('downloadDiscard'));
    expect(downloads.items, isEmpty);

    // Load checks answer the engine.
    browser.onCheckLoad = (tab, url) async => safety.checkUrl(url) == null;
    Object? answer;
    await messenger.handlePlatformMessage(
      ch.name,
      ch.codec.encodeMethodCall(
        const MethodCall('checkLoad', {
          'tab': 1,
          'value': 'https://www.evil.example/',
        }),
      ),
      (d) => answer = ch.codec.decodeEnvelope(d!),
    );
    expect(answer, isFalse);
  }, skip: skip);
}
