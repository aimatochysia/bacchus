// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:bacchus/src/app_settings.dart';
import 'package:bacchus/src/browser_controller.dart';
import 'package:bacchus/src/mixer_sheet.dart';
import 'package:bacchus/src/popup_policy.dart';
import 'package:bacchus/src/safety.dart';
import 'package:bacchus/src/settings_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const ch = MethodChannel('bacchus/browser');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  var nextTab = 1;

  setUp(() {
    calls = [];
    messenger.setMockMethodCallHandler(ch, (c) async {
      calls.add(c);
      if (c.method == 'newTab') return nextTab++;
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(ch, null));

  Future<void> send(String m, Map<String, Object?> a) =>
      messenger.handlePlatformMessage(
        ch.name,
        ch.codec.encodeMethodCall(MethodCall(m, a)),
        (_) {},
      );

  testWidgets('mixer lists tabs with sound and controls each', (tester) async {
    final browser = BrowserController(channel: ch);
    final quiet = await browser.newTab(url: 'https://quiet.example/');
    final music = await browser.newTab(url: 'https://www.music.example/a');
    final secret = await browser.newTab(
      private: true,
      url: 'https://secret.example/',
    );
    await send('onMedia', {
      'tab': music,
      'value': {
        'active': true,
        'playing': true,
        'title': 'A song',
        'volume': 100,
        'muted': false,
      },
    });
    await send('onMedia', {
      'tab': secret,
      'value': {
        'active': true,
        'playing': false,
        'title': '',
        'volume': 100,
        'muted': false,
      },
    });
    expect(browser.anyPlaying, isTrue);
    expect(browser.soundTabs.map((t) => t.id), [music, secret]);

    TabState? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MixerSheet(browser: browser, onOpenTab: (t) => opened = t),
        ),
      ),
    );
    expect(find.text('A song'), findsOneWidget);
    expect(find.text('music.example'), findsOneWidget);
    expect(find.text('Private · secret.example'), findsOneWidget);
    expect(find.textContaining('quiet'), findsNothing);
    expect(find.byType(Slider), findsNWidgets(2));
    expect(quiet, isNot(music));

    // Pause the one that plays.
    await tester.tap(find.byTooltip('Pause'));
    expect(calls.where((c) => c.method == 'mediaControl').single.arguments, {
      'tab': music,
      'action': 'pause',
    });

    // Volume: drag the first slider to the left end.
    final slider = find.byType(Slider).first;
    await tester.drag(slider, const Offset(-2000, 0));
    await tester.pump();
    final vol = calls.lastWhere((c) => c.method == 'mediaVolume');
    expect((vol.arguments as Map)['tab'], music);
    expect((vol.arguments as Map)['volume'], 0);
    expect(find.text('0 %'), findsOneWidget);

    // Mute turns the slider off.
    await tester.tap(find.byTooltip('Mute').first);
    await tester.pump();
    expect(calls.lastWhere((c) => c.method == 'mediaMute').arguments, {
      'tab': music,
      'muted': true,
    });
    expect(find.text('Muted'), findsOneWidget);
    expect(tester.widget<Slider>(find.byType(Slider).first).onChanged, isNull);

    await tester.tap(find.text('A song'));
    expect(opened?.id, music);

    // Nothing left playing: the empty text.
    await send('onMedia', {
      'tab': music,
      'value': {'active': false, 'playing': false},
    });
    await send('onMedia', {
      'tab': secret,
      'value': {'active': false, 'playing': false},
    });
    await tester.pump();
    expect(find.textContaining('Nothing is playing'), findsOneWidget);
    expect(browser.anyPlaying, isFalse);
  });

  test('mixer title falls back to the page', () {
    final t = TabState(1, private: false)
      ..title = 'Page'
      ..url = 'https://p.example/';
    expect(mixerTitle(t), t.label);
    t.mediaTitle = '  Track  ';
    expect(mixerTitle(t), 'Track');
  });

  testWidgets('mixer button fades and rests against a side', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MixerBubble(onTap: () => taps++)),
      ),
    );
    double opacity() =>
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;
    expect(opacity(), 0.85);
    await tester.pump(const Duration(seconds: 4));
    expect(opacity(), 0.35);
    await tester.tap(find.bySemanticsLabel('Audio mixer'));
    await tester.pump();
    expect(taps, 1);
    expect(opacity(), 0.85);
    await tester.pump(const Duration(seconds: 2));
    expect(opacity(), 0.85);

    // Dragged near the left, it rests on the left edge.
    final size = tester.getSize(find.byType(Scaffold));
    await tester.drag(
      find.bySemanticsLabel('Audio mixer'),
      Offset(-size.width + 120, 0),
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.bySemanticsLabel('Audio mixer')).dx, 0);
    await tester.pump(const Duration(seconds: 4));
  });

  group('Settings, Audio', () {
    Future<AppSettings> open(
      WidgetTester tester, {
      required bool allowed,
      List<String>? log,
    }) async {
      final settings = AppSettings();
      await tester.pumpWidget(
        MaterialApp(
          home: SettingsScreen(
            settings: settings,
            popups: PopupPolicy(),
            safety: Safety(null),
            onUpdateLists: () async {},
            canDrawOverlays: () async {
              log?.add('can');
              return allowed;
            },
            askOverlay: () async {
              log?.add('ask');
              return true;
            },
          ),
        ),
      );
      await tester.scrollUntilVisible(
        find.text('Floating mixer button'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      return settings;
    }

    Future<void> choose(WidgetTester tester, String label) async {
      await tester.tap(find.byType(DropdownButton<String>).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    testWidgets('defaults: in Bacchus, background on, one tab at a time', (
      tester,
    ) async {
      final s = await open(tester, allowed: false);
      expect(s.audioFloating, 'app');
      expect(s.audioBackground, isTrue);
      expect(s.audioMultiple, isFalse);
      await choose(tester, AppSettings.audioFloatingChoices['off']!);
      expect(s.audioFloating, 'off');
    });

    testWidgets('everywhere asks only then, and stays in Bacchus if refused', (
      tester,
    ) async {
      final log = <String>[];
      final s = await open(tester, allowed: false, log: log);
      expect(log, isEmpty);
      await choose(tester, AppSettings.audioFloatingChoices['everywhere']!);
      expect(log, ['can']);
      expect(find.text('Show the button over other apps?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(log, ['can']);
      expect(s.audioFloating, 'app');
    });

    testWidgets('everywhere with the permission already given', (tester) async {
      final s = await open(tester, allowed: true);
      await choose(tester, AppSettings.audioFloatingChoices['everywhere']!);
      expect(find.text('Show the button over other apps?'), findsNothing);
      expect(s.audioFloating, 'everywhere');
    });
  });
}
