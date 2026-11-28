// Desktop site and zoom per main domain, against the real Rust store (host
// build, see store_ffi_test.dart), plus the screen wiring with a fake engine.

import 'dart:io';

import 'package:bacchus/src/app_settings.dart';
import 'package:bacchus/src/browser_controller.dart';
import 'package:bacchus/src/browser_screen.dart';
import 'package:bacchus/src/core/native.dart';
import 'package:bacchus/src/core/store.dart';
import 'package:bacchus/src/site_prefs.dart';
import 'package:bacchus/src/url_input.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _channel = MethodChannel('bacchus/browser');

void main() {
  final lib = File('../core/target/release/libbacchus_core.so');
  final skip = lib.existsSync() || Platform.environment['CI'] == 'true'
      ? false
      : 'host libbacchus_core.so not built';

  test('main domain', () {
    expect(mainDomain('https://m.youtube.com/watch?v=1'), 'youtube.com');
    expect(mainDomain('https://www.youtube.com/'), 'youtube.com');
    expect(mainDomain('https://youtube.com/'), 'youtube.com');
    expect(mainDomain('https://news.bbc.co.uk/x'), 'bbc.co.uk');
    expect(mainDomain('http://192.168.1.10:8080/'), '192.168.1.10');
    expect(mainDomain('http://localhost:3000/'), 'localhost');
    expect(mainDomain('about:blank'), '');
    expect(
      desktopUrl('https://m.youtube.com/watch?v=1'),
      'https://youtube.com/watch?v=1',
    );
    expect(desktopUrl('https://mobile.twitter.com/a'), 'https://twitter.com/a');
    expect(desktopUrl('https://www.example.com/'), isNull);
    expect(desktopUrl('https://m.com/'), isNull, reason: 'nothing left');
  });

  group('with the store', () {
    late NativeCore core;
    late Directory dir;
    late Store store;
    late AppSettings settings;
    late SitePrefs prefs;

    setUp(() {
      core = NativeCore.load(path: lib.absolute.path);
      dir = Directory.systemTemp.createTempSync('bacchus');
      final key = core.call('core.new_key') as String;
      store = Store.openWith(core, '${dir.path}/s.bin', key);
      settings = AppSettings(store);
      prefs = SitePrefs(store, settings);
    });
    tearDown(() {
      prefs.dispose();
      settings.dispose();
      core.call('store.close');
      dir.deleteSync(recursive: true);
    });

    test('zoom is kept per main domain, private tabs never save', () {
      prefs.setZoom('https://m.youtube.com/a', 150, private: false);
      expect(prefs.zoomFor('https://www.youtube.com/b', private: false), 150);
      expect(
        prefs.zoomFor('https://youtube.com/', private: true),
        150,
        reason: 'private tabs use what normal tabs saved',
      );
      expect(prefs.zoomFor('https://other.example/', private: false), 100);
      expect(store.site('https://youtube.com')['zoom'], 150);

      prefs.setZoom('https://a.example/', 80, private: true);
      expect(prefs.zoomFor('https://a.example/', private: true), 80);
      expect(prefs.zoomFor('https://a.example/', private: false), 100);
      expect(store.site('https://a.example')['zoom'], isNull);
      expect(prefs.extensionConfig(), {
        'zoom': {'youtube.com': 150},
        'privateZoom': {'a.example': 80},
      });
      prefs.clearPrivate();
      expect(prefs.zoomFor('https://a.example/', private: true), 100);

      expect(
        prefs.step('https://youtube.com/', private: false, zoomIn: true),
        170,
      );
      expect(
        prefs.step('https://youtube.com/', private: false, zoomIn: false),
        133,
      );
      prefs.setZoom('https://youtube.com/', 100, private: false);
      expect(store.sites(), isEmpty, reason: '100 % is not saved');
    });

    test('desktop site per main domain and always desktop', () {
      expect(prefs.desktopFor('https://youtube.com/', private: false), isFalse);
      prefs.setDesktop('https://m.youtube.com/', true, private: false);
      expect(
        prefs.desktopFor('https://www.youtube.com/', private: false),
        isTrue,
      );
      expect(
        prefs.desktopFor('https://www.youtube.com/', private: true),
        isTrue,
      );
      prefs.setDesktop('https://b.example/', true, private: true);
      expect(prefs.desktopFor('https://b.example/', private: false), isFalse);
      expect(store.site('https://b.example')['desktop'], isNull);

      settings.alwaysDesktop = true;
      expect(prefs.desktopFor('https://c.example/', private: false), isTrue);
      prefs.setDesktop('https://c.example/', false, private: false);
      expect(prefs.desktopFor('https://c.example/', private: false), isFalse);
      expect(store.site('https://c.example')['desktop'], false);
      // Same as the setting: nothing remembered.
      prefs.setDesktop('https://youtube.com/', true, private: false);
      expect(store.site('https://youtube.com')['desktop'], isNull);

      prefs.setZoom('https://c.example/', 120, private: false);
      expect(prefs.saved().map((e) => (e.domain, e.zoom, e.desktop)), [
        ('c.example', 120, false),
      ]);
      // Other site settings stay when the zoom is reset.
      store.setSite('https://c.example', {
        ...store.site('https://c.example'),
        'shields_off': true,
      });
      prefs.reset('c.example');
      expect(prefs.saved(), isEmpty);
      expect(store.site('https://c.example')['shields_off'], true);

      prefs.setZoom('https://d.example/', 90, private: false);
      prefs.forget('https://sub.d.example/page');
      expect(prefs.saved(), isEmpty, reason: 'forget clears the main domain');
    }, skip: skip);
  }, skip: skip != false);

  testWidgets('menu, zoom keys and loads ask for the desktop site', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    var next = 0;
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      if (call.method == 'newTab') return ++next;
      return null;
    });
    for (final ch in ['bacchus/app', 'bacchus/files', 'bacchus/auth']) {
      m.setMockMethodCallHandler(MethodChannel(ch), (_) async => null);
    }
    Future<Object?> emit(String method, int tab, Object? value) async {
      Object? reply;
      final data = const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, {'tab': tab, 'value': value}),
      );
      await m.handlePlatformMessage(_channel.name, data, (r) {
        if (r != null) {
          reply = const StandardMethodCodec().decodeEnvelope(r);
        }
      });
      return reply;
    }

    // Tall enough for the whole menu.
    tester.view.physicalSize = const Size(1080, 3200);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final browser = BrowserController();
    addTearDown(browser.dispose);
    await tester.pumpWidget(
      MaterialApp(home: BrowserScreen(controller: browser)),
    );
    await tester.pump();
    final tab = browser.active!.id;
    await emit('onPageStart', tab, 'https://m.example.com/page');
    await emit('onPageStop', tab, null);
    await tester.pump();

    // Loads are answered with which site to ask for.
    expect(await emit('checkLoad', tab, 'https://m.example.com/x'), {
      'allow': true,
      'desktop': false,
    });

    // Menu → Desktop site: switched and loaded without "m.".
    await tester.tap(find.byTooltip('Menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Desktop site'));
    await tester.pumpAndSettle();
    final set = calls.lastWhere((c) => c.method == 'setDesktop');
    expect(set.arguments, {
      'tab': tab,
      'on': true,
      'url': 'https://example.com/page',
    });
    expect(await emit('checkLoad', tab, 'https://www.example.com/y'), {
      'allow': true,
      'desktop': true,
    }, reason: 'remembered for the main domain');

    // A new tab on that site opens as a desktop site.
    await browser.newTab(url: 'https://example.com/z');
    expect(
      (calls.lastWhere((c) => c.method == 'newTab').arguments
          as Map)['desktop'],
      true,
    );
    await browser.selectTab(tab);
    await tester.pump();

    // Ctrl+plus shows the zoom bar; Ctrl+0 goes back to 100 %.
    await emit('onShortcut', -1, 'zoomIn');
    await tester.pumpAndSettle();
    expect(find.text('110 %'), findsOneWidget);
    expect(find.text('Zoom for this site'), findsOneWidget);
    await tester.tap(find.byTooltip('Zoom in'));
    await tester.pumpAndSettle();
    expect(find.text('120 %'), findsOneWidget);
    final dark = calls.lastWhere((c) => c.method == 'darkConfig');
    expect((dark.arguments as Map)['zoom'], {'example.com': 120});
    await emit('onShortcut', -1, 'zoomReset');
    await tester.pumpAndSettle();
    expect(find.text('100 %'), findsOneWidget);
    await tester.tap(find.byTooltip('Close zoom'));
    await tester.pumpAndSettle();
    expect(find.text('100 %'), findsNothing);
  });
}
