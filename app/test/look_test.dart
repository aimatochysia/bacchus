// Themes, tab cards and new tab page pictures (step 9), with a fake engine
// channel and fake picture files.

import 'package:bacchus/src/app_settings.dart';
import 'package:bacchus/src/browser_controller.dart';
import 'package:bacchus/src/look.dart';
import 'package:bacchus/src/look_settings.dart';
import 'package:bacchus/src/tabs_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// A 1×1 PNG, as a stand-in preview.
final _png = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0xF0,
  0x1F, 0x00, 0x05, 0x00, 0x01, 0xFF, 0x89, 0x99, 0x3D, 0x1D, 0x00, 0x00,
  0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('look settings', () {
    test('defaults, and unknown values fall back', () {
      final s = AppSettings();
      expect(s.themeMode, 'system');
      expect(s.accent, AppSettings.defaultAccent);
      expect(s.privateAccent, AppSettings.defaultPrivateAccent);
      expect(s.tabView, 'list');
      expect(s.background, isFalse);
      expect(s.privateBackground, 'none');
      expect(s.backgroundDim, 30);
      s.themeMode = 'neon';
      s.tabView = 'tiles';
      s.accent = 0xFF123456; // not one of the choices
      expect(s.themeMode, 'system');
      expect(s.tabView, 'list');
      expect(s.accent, AppSettings.defaultAccent);
      s.accent = 0xFF00897B;
      expect(s.accent, 0xFF00897B);
    });

    test('dim stays between 0 and 80', () {
      final s = AppSettings();
      s.backgroundDim = 95;
      expect(s.backgroundDim, 80);
      s.backgroundDim = -5;
      expect(s.backgroundDim, 0);
    });

    test('tab card columns: 2 on phones, 3 or 4 on tablets', () {
      expect(tabCardColumns(360), 2);
      expect(tabCardColumns(599), 2);
      expect(tabCardColumns(700), 3);
      expect(tabCardColumns(1280), 4);
    });
  });

  group('backgrounds', () {
    late AppSettings s;
    late Map<String, String> files;
    late Backgrounds b;
    String? next;

    setUp(() {
      s = AppSettings();
      files = {};
      next = null;
      b = Backgrounds(
        s,
        find: (slot) async => files[slot],
        pick: (slot) async {
          final p = next;
          if (p != null) files[slot] = p;
          return p;
        },
        remove: (slot) async => files.remove(slot),
      );
    });

    test('none until a picture is picked', () async {
      await b.load();
      expect(b.forTab(private: false), isNull);
      expect(b.forTab(private: true), isNull);
    });

    test('a cancelled pick changes nothing', () async {
      await b.load();
      final v = s.backgroundVersion;
      expect(await b.pick('normal'), isFalse);
      expect(s.background, isFalse);
      expect(s.backgroundVersion, v);
    });

    test('normal picture; private tabs follow their own choice', () async {
      next = '/app/backgrounds/normal.jpg';
      final v = s.backgroundVersion;
      expect(await b.pick('normal'), isTrue);
      expect(s.background, isTrue);
      expect(s.backgroundVersion, v + 1);
      expect(b.forTab(private: false), '/app/backgrounds/normal.jpg');
      expect(b.forTab(private: true), isNull, reason: 'none by default');
      s.privateBackground = 'same';
      expect(b.forTab(private: true), '/app/backgrounds/normal.jpg');
      next = '/app/backgrounds/private.jpg';
      await b.pick('private');
      expect(s.privateBackground, 'own');
      expect(b.forTab(private: true), '/app/backgrounds/private.jpg');
      expect(b.forTab(private: false), '/app/backgrounds/normal.jpg');
    });

    test('remove deletes the file and turns it off', () async {
      files['normal'] = '/n.jpg';
      files['private'] = '/p.jpg';
      s.background = true;
      s.privateBackground = 'own';
      await b.load();
      expect(b.forTab(private: true), '/p.jpg');
      await b.remove('private');
      expect(files.containsKey('private'), isFalse);
      expect(s.privateBackground, 'none');
      await b.remove('normal');
      expect(files, isEmpty);
      expect(s.background, isFalse);
      expect(b.forTab(private: false), isNull);
    });

    test('a saved picture is found again after a restart', () async {
      files['normal'] = '/n.jpg';
      s.background = true;
      await b.load();
      expect(b.forTab(private: false), '/n.jpg');
    });
  });

  group('tab cards', () {
    const channel = MethodChannel('test/look');
    final calls = <MethodCall>[];
    var next = 0;
    late BrowserController browser;

    setUp(() {
      calls.clear();
      next = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return switch (call.method) {
              'newTab' => ++next,
              'tabPreview' => _png,
              _ => null,
            };
          });
      browser = BrowserController(channel: channel);
    });

    tearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    test('a preview is taken of the tab being left, kept in memory', () async {
      final a = await browser.newTab(url: 'https://example.com/');
      await browser.newTab(url: 'https://example.org/');
      // Leaving tab a (a page, not blank) took its preview.
      expect(calls.where((c) => c.method == 'tabPreview'), hasLength(1));
      expect(browser.preview(a), isNotNull);
      await browser.closeTab(a);
      expect(browser.preview(a), isNull, reason: 'dropped with the tab');
    });

    test('blank tabs get no preview', () async {
      await browser.newTab();
      await browser.newTab();
      expect(calls.where((c) => c.method == 'tabPreview'), isEmpty);
    });

    test('burn drops every preview', () async {
      final a = await browser.newTab(url: 'https://example.com/');
      await browser.newTab(private: true, url: 'https://example.net/');
      expect(browser.preview(a), isNotNull);
      await browser.burn();
      expect(browser.preview(a), isNull);
    });

    testWidgets('normal and private tabs are on separate pages', (
      tester,
    ) async {
      await browser.newTab(url: 'https://example.com/');
      await browser.newTab(url: 'https://example.org/');
      await browser.newTab(private: true, url: 'https://secret.example/');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TabsSheet(
              browser: browser,
              onNewTab: ({required private}) {},
              cards: true,
            ),
          ),
        ),
      );
      // Opens on the page of the tab in front: the private one.
      expect(find.text('Private (1)'), findsOneWidget);
      expect(find.text('Tabs (2)'), findsOneWidget);
      expect(find.text('secret.example'), findsWidgets);
      expect(find.text('example.com'), findsNothing);
      await tester.tap(find.text('Tabs (2)'));
      await tester.pump();
      expect(find.text('secret.example'), findsNothing);
      // The left private tab's card has its preview; others a placeholder.
      expect(find.byType(Image), findsWidgets);
      expect(find.byTooltip('Close tab'), findsNWidgets(2));
    });
  });

  testWidgets('accent picker marks the chosen colour', (tester) async {
    int? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AccentPicker(
            value: AppSettings.defaultAccent,
            onChanged: (v) => picked = v,
          ),
        ),
      ),
    );
    expect(find.byIcon(Icons.check), findsOneWidget);
    await tester.tap(find.byTooltip('Teal'));
    expect(picked, 0xFF00897B);
  });
}
