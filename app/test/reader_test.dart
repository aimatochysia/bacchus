// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:bacchus/src/app_settings.dart';
import 'package:bacchus/src/browser_controller.dart';
import 'package:bacchus/src/reader_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const ch = MethodChannel('bacchus/browser');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Future<void> send(String m, Map<String, Object?> a) =>
      messenger.handlePlatformMessage(
        ch.name,
        ch.codec.encodeMethodCall(MethodCall(m, a)),
        (_) {},
      );

  test('reader style follows the settings, auto by the dark look', () {
    final s = AppSettings();
    expect(readerStyle(s, dark: false), {
      'font': 'sans',
      'size': 18,
      'width': 'medium',
      'theme': 'light',
    });
    expect(readerStyle(s, dark: true)['theme'], 'dark');
    s
      ..readerFont = 'serif'
      ..readerSize = 40
      ..readerWidth = 'wide'
      ..readerTheme = 'sepia';
    expect(readerStyle(s, dark: true), {
      'font': 'serif',
      'size': 28,
      'width': 'wide',
      'theme': 'sepia',
    });
    s.readerTheme = 'nonsense';
    expect(s.readerTheme, 'auto');
  });

  test('reader state comes from the page and resets on a new page', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(ch, (c) async {
      calls.add(c);
      if (c.method == 'newTab') return 1;
      if (c.method.startsWith('reader')) return true;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(ch, null));
    final browser = BrowserController(channel: ch);
    final id = await browser.newTab(url: 'https://news.example/a');
    final t = browser.active!;
    var heard = 0;
    browser.onReader = (_) => heard++;
    await send('onReader', {
      'tab': id,
      'value': {'readerable': true, 'on': false},
    });
    expect(t.readerable, isTrue);
    expect(t.readerOn, isFalse);
    expect(await browser.readerShow(id, {'theme': 'dark'}), isTrue);
    expect(calls.last.method, 'readerShow');
    expect(calls.last.arguments, {
      'tab': id,
      'style': {'theme': 'dark'},
    });
    await send('onReader', {
      'tab': id,
      'value': {'readerable': true, 'on': true, 'title': 'A', 'error': ''},
    });
    expect(t.readerOn, isTrue);
    await send('onReader', {
      'tab': id,
      'value': {'readerable': true, 'on': false, 'error': 'no article found'},
    });
    expect(t.readerError, 'no article found');
    expect(heard, 3);
    await send('onPageStart', {'tab': id, 'value': 'https://news.example/b'});
    expect(t.readerable, isFalse);
    expect(t.readerOn, isFalse);
    expect(t.readerError, '');
  });

  testWidgets('reader sheet changes the settings and closes', (tester) async {
    final s = AppSettings();
    var closed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReaderSheet(settings: s, onClose: () => closed++),
        ),
      ),
    );
    await tester.tap(find.text('Serif'));
    await tester.pump();
    expect(s.readerFont, 'serif');
    await tester.tap(find.byTooltip('Larger text'));
    await tester.pump();
    expect(s.readerSize, 19);
    await tester.tap(find.text('Wide'));
    await tester.pump();
    expect(s.readerWidth, 'wide');
    await tester.tap(find.text('Sepia'));
    await tester.pump();
    expect(s.readerTheme, 'sepia');
    s.readerSize = 28;
    await tester.pump();
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.byIcon(Icons.text_increase),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNull,
    );
    await tester.ensureVisible(find.text('Close reader view'));
    await tester.tap(find.text('Close reader view'));
    expect(closed, 1);
  });
}
