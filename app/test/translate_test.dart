// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:bacchus/src/browser_controller.dart';
import 'package:bacchus/src/translate_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const ch = MethodChannel('bacchus/browser');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  var supported = true;
  var nextTab = 1;

  const langs = [
    {'code': 'de', 'name': 'German'},
    {'code': 'en', 'name': 'English'},
    {'code': 'fr', 'name': 'French'},
  ];

  setUp(() {
    calls = [];
    supported = true;
    messenger.setMockMethodCallHandler(ch, (c) async {
      calls.add(c);
      switch (c.method) {
        case 'newTab':
          return nextTab++;
        case 'translateInfo':
          return supported
              ? {
                  'supported': true,
                  'preferred': ['en-US', 'fr'],
                  'from': langs,
                  'to': langs,
                }
              : {'supported': false};
        case 'translateDownloadSize':
          return 21 * 1024 * 1024;
        case 'translateLanguageSettings':
          return {'de': 'offer', 'ja': 'never'};
        case 'translateNeverSite':
          return false;
        case 'translateModels':
          return [
            {
              'code': 'de',
              'name': 'German',
              'downloaded': true,
              'size': 20000000,
            },
            {
              'code': 'fr',
              'name': 'French',
              'downloaded': false,
              'size': 18000000,
            },
          ];
        case 'translateNeverSites':
          return ['https://www.zeitung.example'];
      }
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

  test('languages, targets and error words', () {
    final info = TranslateInfo.fromMap({
      'supported': true,
      'preferred': ['en-US', 'fr'],
      'from': langs,
      'to': langs,
    });
    expect(info.name('de'), 'German');
    expect(info.name('en-GB'), 'English');
    expect(info.name('xx'), 'xx');
    // en-US isn't offered, its base language is.
    expect(pickTarget(info, '', 'de'), 'en');
    expect(pickTarget(info, 'fr', 'de'), 'fr');
    // Never the page's own language.
    expect(pickTarget(info, '', 'en'), 'fr');
    expect(baseLanguage('pt-BR'), 'pt');
    expect(translateErrorText(''), '');
    expect(
      translateErrorText('model_could_not_download'),
      contains('downloaded'),
    );
    expect(translateErrorText('engine_not_supported'), contains("can't"));
    expect(megabytes(21 * 1024 * 1024), '21 MB');
    expect(megabytes(3 * 1024 * 1024 ~/ 2), '1.5 MB');
  });

  test('translation state from Gecko, reset on a new page', () async {
    final browser = BrowserController(channel: ch);
    final id = await browser.newTab(url: 'https://zeitung.example/a');
    final t = browser.active!;
    await send('onTranslate', {
      'tab': id,
      'value': {
        'from': null,
        'to': null,
        'docLang': 'de',
        'userLang': 'en',
        'supported': true,
        'engineReady': false,
        'visible': false,
      },
    });
    expect(t.translateExpected, isTrue);
    expect(t.translated, isFalse);
    await send('onTranslate', {
      'tab': id,
      'value': {
        'from': 'de',
        'to': 'en',
        'docLang': 'de',
        'userLang': 'en',
        'supported': true,
        'engineReady': true,
        'visible': true,
      },
    });
    expect(t.translated, isTrue);
    expect(t.translateVisible, isTrue);
    await send('onPageStart', {
      'tab': id,
      'value': 'https://zeitung.example/b',
    });
    expect(t.translated, isFalse);
    expect(t.translateExpected, isFalse);

    // Same language, other region: nothing to offer.
    await send('onTranslate', {
      'tab': id,
      'value': {'docLang': 'en-GB', 'userLang': 'en-US', 'supported': true},
    });
    expect(t.translateExpected, isFalse);
    // Gecko's own offer counts.
    await send('onTranslate', {
      'tab': id,
      'value': {'expected': true},
    });
    expect(t.translateExpected, isTrue);
  });

  Future<TabState> openSheet(
    WidgetTester tester, {
    bool private = false,
  }) async {
    final browser = BrowserController(channel: ch);
    await browser.newTab(url: 'https://zeitung.example/a', private: private);
    final t = browser.active!
      ..translateDocLang = 'de'
      ..translateUserLang = 'en'
      ..translateExpected = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TranslateSheet(browser: browser, tab: t),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return t;
  }

  testWidgets('translate sheet: German to English, with the download', (
    tester,
  ) async {
    final t = await openSheet(tester);
    expect(find.text('German'), findsOneWidget);
    expect(find.text('English'), findsOneWidget);
    expect(find.textContaining('Downloads 21 MB once'), findsOneWidget);
    expect(find.text('Never translate this site'), findsOneWidget);
    await tester.tap(find.text('Translate'));
    await tester.pump();
    final call = calls.lastWhere((c) => c.method == 'translatePage');
    expect(call.arguments, {'tab': t.id, 'from': 'de', 'to': 'en'});

    await tester.tap(find.text('Always translate German'));
    await tester.pump();
    expect(
      calls.lastWhere((c) => c.method == 'translateSetLanguage').arguments,
      {'language': 'de', 'setting': 'always'},
    );
    await tester.tap(find.text('Never translate this site'));
    await tester.pump();
    expect(
      calls.lastWhere((c) => c.method == 'translateSetNeverSite').arguments,
      {'tab': t.id, 'never': true},
    );
  });

  testWidgets('a private tab never saves the site', (tester) async {
    await openSheet(tester, private: true);
    expect(find.text('Never translate this site'), findsNothing);
    expect(calls.where((c) => c.method == 'translateNeverSite'), isEmpty);
  });

  testWidgets('a phone without the translator says so', (tester) async {
    supported = false;
    await openSheet(tester);
    expect(
      find.textContaining("isn't available on this phone"),
      findsOneWidget,
    );
    expect(find.text('Translate'), findsNothing);
  });

  testWidgets('translation settings list languages and sites', (tester) async {
    final browser = BrowserController(channel: ch);
    await tester.pumpWidget(
      MaterialApp(home: TranslationSettingsScreen(browser: browser)),
    );
    await tester.pumpAndSettle();
    expect(find.text('German'), findsOneWidget);
    expect(find.text('zeitung.example'), findsNothing);
    expect(find.text('www.zeitung.example'), findsOneWidget);
    await tester.tap(find.byTooltip('Delete German'));
    await tester.pumpAndSettle();
    expect(calls.lastWhere((c) => c.method == 'translateModel').arguments, {
      'language': 'de',
      'op': 'delete',
      'level': 'language',
    });
    await tester.tap(find.byTooltip('Translate this site again'));
    await tester.pumpAndSettle();
    expect(
      calls.lastWhere((c) => c.method == 'translateSetNeverSiteFor').arguments,
      {'origin': 'https://www.zeitung.example', 'never': false},
    );
  });
}
