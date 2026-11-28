// Session restore and recently closed tabs, against the real Rust store
// (host build, see store_ffi_test.dart) and a fake engine channel.

import 'dart:io';

import 'package:bacchus/src/app_settings.dart';
import 'package:bacchus/src/browser_controller.dart';
import 'package:bacchus/src/core/native.dart';
import 'package:bacchus/src/core/store.dart';
import 'package:bacchus/src/tab_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Stands in for BrowserChannel.kt: hands out tab ids and records calls.
class FakeEngine {
  FakeEngine(this.channel) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'newTab') return ++_next;
          return null;
        });
  }
  final MethodChannel channel;
  final calls = <MethodCall>[];
  int _next = 0;

  /// Sends an engine event to Dart, as the Kotlin side does.
  Future<void> emit(String method, int tab, Object? value) async {
    final data = const StandardMethodCodec().encodeMethodCall(
      MethodCall(method, {'tab': tab, 'value': value}),
    );
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(channel.name, data, (_) {});
  }

  void dispose() => TestDefaultBinaryMessengerBinding
      .instance
      .defaultBinaryMessenger
      .setMockMethodCallHandler(channel, null);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final lib = File('../core/target/release/libbacchus_core.so');
  final skip = lib.existsSync() || Platform.environment['CI'] == 'true'
      ? false
      : 'host libbacchus_core.so not built';

  late NativeCore core;
  late Directory dir;
  late String key;
  late String path;

  setUp(() {
    core = NativeCore.load(path: lib.absolute.path);
    dir = Directory.systemTemp.createTempSync('bacchus');
    key = core.call('core.new_key') as String;
    path = '${dir.path}/s.bin';
  });
  tearDown(() {
    try {
      core.call('store.close');
    } on Object {
      // Not open.
    }
    dir.deleteSync(recursive: true);
  });

  Store reopen() {
    try {
      core.call('store.close');
    } on Object {
      // Not open yet.
    }
    return Store.openWith(core, path, key);
  }

  test('store keeps open and closed tabs', () {
    final store = reopen();
    expect(store.tabs().open, isEmpty);
    store.setOpenTabs([
      SavedTab('https://a.com/', 'A', state: 'sa'),
      SavedTab('https://b.com/', 'B'),
    ], 1);
    for (var i = 0; i < 30; i++) {
      store.addClosedTab(SavedTab('https://c$i.com/', 'C$i'));
    }
    var t = reopen().tabs();
    expect(t.open.map((x) => x.url), ['https://a.com/', 'https://b.com/']);
    expect(t.open.first.state, 'sa');
    expect(t.selected, 1);
    expect(t.closed.length, 25);
    expect(t.closed.first.url, 'https://c29.com/');
    expect(t.closed.first.closed, isNotNull);

    final s = reopen();
    expect(s.takeClosedTab(0).url, 'https://c29.com/');
    s.clearClosedTabs();
    t = s.tabs();
    expect(t.closed, isEmpty);
    expect(t.open.length, 2);
    s.clearTabs();
    expect(reopen().tabs().open, isEmpty);

    // Nothing readable in the file.
    final raw = String.fromCharCodes(File(path).readAsBytesSync());
    expect(raw.contains('a.com'), isFalse);
  }, skip: skip);

  test('open tabs come back after a restart', () async {
    var store = reopen();
    var engine = FakeEngine(const MethodChannel('bacchus/browser'));
    var browser = BrowserController();
    var settings = AppSettings(store);
    var session = TabSession(
      browser,
      store,
      settings,
      saveDelay: Duration.zero,
    );

    final a = await browser.newTab(url: 'https://a.com/');
    final b = await browser.newTab(url: 'https://b.com/');
    await browser.newTab(private: true, url: 'https://secret.com/');
    await browser.newTab(url: 'about:blank');
    await engine.emit('onSessionState', a, 'state-a');
    await engine.emit('onSessionState', b, 'state-b');
    await browser.selectTab(a);
    session.flush();

    // Only http(s) normal tabs are saved; the private one never is.
    final saved = store.tabs();
    expect(saved.open.map((t) => t.url), ['https://a.com/', 'https://b.com/']);
    expect(saved.open.map((t) => t.state), ['state-a', 'state-b']);
    expect(saved.selected, 0);

    // Restart.
    session.dispose();
    browser.dispose();
    settings.dispose();
    engine.dispose();
    store = reopen();
    engine = FakeEngine(const MethodChannel('bacchus/browser'));
    browser = BrowserController();
    settings = AppSettings(store);
    session = TabSession(browser, store, settings, saveDelay: Duration.zero);

    expect(await session.restore(), 2);
    expect(browser.tabs.map((t) => t.url), [
      'https://a.com/',
      'https://b.com/',
    ]);
    expect(browser.active?.url, 'https://a.com/');
    final opened = engine.calls.where((c) => c.method == 'newTab').toList();
    expect(opened.map((c) => (c.arguments as Map)['state']), [
      'state-a',
      'state-b',
    ]);
    // Restored tabs are not selected one by one; only the saved one is.
    expect(opened.every((c) => (c.arguments as Map)['select'] == false), true);

    // Restore off: nothing comes back next time.
    settings.restoreTabs = false;
    expect(store.tabs().open, isEmpty);
    session.dispose();
    browser.dispose();
    settings.dispose();
    engine.dispose();
  }, skip: skip);

  test('recently closed tabs', () async {
    final store = reopen();
    final engine = FakeEngine(const MethodChannel('bacchus/browser'));
    final browser = BrowserController();
    final settings = AppSettings(store);
    final session = TabSession(
      browser,
      store,
      settings,
      saveDelay: Duration.zero,
    );
    addTearDown(() {
      session.dispose();
      browser.dispose();
      settings.dispose();
      engine.dispose();
    });

    final a = await browser.newTab(url: 'https://a.com/', title: 'A');
    final p = await browser.newTab(private: true, url: 'https://p.com/');
    await engine.emit('onSessionState', a, 'state-a');
    await browser.closeTab(a);
    await browser.closeTab(p);
    expect(session.closed.map((t) => t.url), ['https://a.com/']);
    expect(store.tabs().closed.single.state, 'state-a');

    // Reopen brings back the history and empties the list.
    final id = await session.reopen();
    expect(browser.tab(id!)?.url, 'https://a.com/');
    final last = engine.calls.lastWhere((c) => c.method == 'newTab');
    expect((last.arguments as Map)['state'], 'state-a');
    expect(session.closed, isEmpty);
    expect(store.tabs().closed, isEmpty);

    // Keeping off: the list is memory only, and the store forgets it.
    await browser.closeTab(id);
    expect(store.tabs().closed.length, 1);
    settings.keepClosedTabs = false;
    expect(store.tabs().closed, isEmpty);
    expect(session.closed.length, 1);
    settings.keepClosedTabs = true;
    expect(store.tabs().closed.length, 1);

    // Burn when leaving: nothing about tabs is written to disk.
    settings.burnOnExit = true;
    expect(store.tabs().closed, isEmpty);
    await browser.newTab(url: 'https://d.com/');
    session.flush();
    expect(store.tabs().open, isEmpty);
    settings.burnOnExit = false;

    // Burn forgets everything.
    await browser.newTab(url: 'https://b.com/');
    session.flush();
    expect(store.tabs().open, isNotEmpty);
    session.clear();
    expect(session.closed, isEmpty);
    final t = store.tabs();
    expect(t.open, isEmpty);
    expect(t.closed, isEmpty);
  }, skip: skip);
}
