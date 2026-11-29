// Per-site fingerprinting relax: which hosts are sent to the engine.

import 'package:bacchus/src/browser_controller.dart';
import 'package:bacchus/src/shields.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const app = MethodChannel('bacchus/app');
  const engine = MethodChannel('test/shields');
  final sent = <List<String>>[];

  setUp(() {
    sent.clear();
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(app, (call) async {
      if (call.method == 'rfpExemptions') return <String>[];
      if (call.method == 'setRfpExemptions') {
        sent.add(List<String>.from((call.arguments as Map)['hosts'] as List));
      }
      return null;
    });
    m.setMockMethodCallHandler(engine, (call) async => null);
  });

  tearDown(() {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(app, null);
    m.setMockMethodCallHandler(engine, null);
  });

  test('a relaxed subdomain also relaxes its main domain', () async {
    final s = ShieldsController(BrowserController(channel: engine), null);
    await s.setFingerprintingRelaxed('https://dash.example.com/login', true);
    expect(sent.last, [
      '*.dash.example.com',
      '*.example.com',
      'dash.example.com',
      'example.com',
    ]);
    expect(s.fingerprintingRelaxed('https://dash.example.com/'), isTrue);
    expect(s.restartNeeded, isTrue);
  });

  test('www sites list their domain once; turning off clears it', () async {
    final s = ShieldsController(BrowserController(channel: engine), null);
    await s.setFingerprintingRelaxed('https://www.example.org/', true);
    expect(sent.last, ['*.example.org', 'example.org']);
    await s.setFingerprintingRelaxed('https://www.example.org/', false);
    expect(sent.last, isEmpty);
  });
}
