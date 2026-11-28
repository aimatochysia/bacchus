// Keyboard shortcuts, system back, find in page, the long-press menu and
// Copy clean address, with a fake engine channel (no native code needed).

import 'package:bacchus/src/browser_controller.dart';
import 'package:bacchus/src/browser_screen.dart';
import 'package:bacchus/src/clean_url.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _browserChannel = MethodChannel('bacchus/browser');

/// Stands in for BrowserChannel.kt.
class FakeEngine {
  FakeEngine() {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_browserChannel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'newTab':
          return ++_next;
        case 'find':
          final args = call.arguments as Map;
          final text = args['text'] as String;
          if (text != 'foo') return {'found': false, 'current': 0, 'total': 0};
          _match = args['backwards'] == true
              ? (_match + 1) % 3
              : (_match + 3 - 1) % 3;
          return {'found': true, 'current': 3 - _match, 'total': 3};
      }
      return null;
    });
    for (final ch in ['bacchus/app', 'bacchus/files', 'bacchus/auth']) {
      m.setMockMethodCallHandler(MethodChannel(ch), (call) async {
        calls.add(call);
        return null;
      });
    }
    m.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') popped++;
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
  }

  final calls = <MethodCall>[];
  int _next = 0;
  int _match = 0;
  int popped = 0;
  String? clipboard;

  Future<void> emit(String method, int tab, Object? value) async {
    final data = const StandardMethodCodec().encodeMethodCall(
      MethodCall(method, {'tab': tab, 'value': value}),
    );
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(_browserChannel.name, data, (_) {});
  }

  Future<void> key(String action) => emit('onShortcut', -1, action);
}

void main() {
  test('clean address drops tracking tags only', () {
    expect(
      cleanUrl('https://a.example/p?id=7&utm_source=x&UTM_Medium=y&fbclid=z#s'),
      'https://a.example/p?id=7#s',
    );
    expect(cleanUrl('https://a.example/?gclid=1'), 'https://a.example/');
    expect(
      cleanUrl('https://a.example/?q=a%20b&x=1'),
      'https://a.example/?q=a%20b&x=1',
    );
    expect(
      cleanUrl('https://youtu.be/abc?si=xyz&t=5'),
      'https://youtu.be/abc?t=5',
    );
    expect(
      cleanUrl('https://open.spotify.com/track/1?si=xyz&feature=k'),
      'https://open.spotify.com/track/1?feature=k',
    );
    expect(
      cleanUrl('https://other.example/?si=1&feature=2'),
      'https://other.example/?si=1&feature=2',
    );
    expect(
      cleanUrl('https://a.example/#?utm_source=x'),
      'https://a.example/#?utm_source=x',
    );
    expect(cleanUrl('not a url'), 'not a url');
  });

  testWidgets('shortcuts, back, find and long-press menu', (tester) async {
    final engine = FakeEngine();
    final browser = BrowserController();
    addTearDown(browser.dispose);
    await tester.pumpWidget(
      MaterialApp(home: BrowserScreen(controller: browser)),
    );
    await tester.pump();
    expect(browser.tabs.length, 1, reason: 'a first tab opens by itself');

    // Ctrl+T, Ctrl+Shift+N, Ctrl+W.
    await engine.key('newTab');
    await tester.pump();
    expect(browser.tabs.length, 2);
    await engine.key('newPrivateTab');
    await tester.pump();
    expect(browser.tabs.length, 3);
    expect(browser.active!.private, isTrue);
    await engine.key('closeTab');
    await tester.pump();
    expect(browser.tabs.length, 2);
    expect(browser.active!.private, isFalse);

    // Ctrl+1 / Ctrl+9 / Ctrl+Tab among tabs of the same kind.
    final first = browser.tabs.first.id;
    final second = browser.tabs.last.id;
    await engine.key('tab1');
    await tester.pump();
    expect(browser.active!.id, first);
    await engine.key('tabLast');
    await tester.pump();
    expect(browser.active!.id, second);
    await engine.key('nextTab');
    await tester.pump();
    expect(browser.active!.id, first, reason: 'wraps around');
    await engine.key('prevTab');
    await tester.pump();
    expect(browser.active!.id, second);
    await engine.key('tab5');
    await tester.pump();
    expect(browser.active!.id, second, reason: 'no 5th tab: nothing happens');

    // Forward button only with somewhere to go.
    await engine.emit('onPageStart', second, 'https://a.example/');
    await engine.emit('onPageStop', second, null);
    await tester.pump();
    expect(find.byTooltip('Forward'), findsNothing);
    await engine.emit('onCanGoForward', second, true);
    await tester.pump();
    expect(find.byTooltip('Forward'), findsOneWidget);
    await tester.tap(find.byTooltip('Forward'));
    expect(engine.calls.last.method, 'forward');

    // Ctrl+F: find bar, count, next / previous, close.
    await engine.key('find');
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Find in page'),
      'foo',
    );
    await tester.pumpAndSettle();
    expect(find.text('1/3'), findsOneWidget);
    await tester.tap(find.byTooltip('Next match'));
    await tester.pumpAndSettle();
    expect(find.text('2/3'), findsOneWidget);
    await tester.tap(find.byTooltip('Previous match'));
    await tester.pumpAndSettle();
    expect(find.text('1/3'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'foo'), 'nothing');
    await tester.pumpAndSettle();
    expect(find.text('No matches'), findsOneWidget);
    // Back closes the find bar first.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('No matches'), findsNothing);
    expect(engine.calls.any((c) => c.method == 'findClear'), isTrue);

    // Back goes back a page when it can.
    await engine.emit('onCanGoBack', second, true);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(engine.calls.last.method, 'back');
    // On the first page it closes the tab, then the app with the last one.
    await engine.emit('onCanGoBack', second, false);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(browser.tabs.length, 1);
    expect(engine.popped, 0);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(engine.popped, 1);

    // Long-press a link with tracking tags.
    final tab = browser.active!.id;
    await engine.emit('onContextMenu', tab, {
      'link': 'https://b.example/x?utm_source=feed&id=2',
      'src': null,
      'type': 'none',
      'title': null,
      'alt': null,
      'text': 'A link',
    });
    await tester.pumpAndSettle();
    expect(find.text('Open in new tab'), findsOneWidget);
    expect(find.text('Open in private tab'), findsOneWidget);
    await tester.tap(find.text('Copy link'));
    await tester.pumpAndSettle();
    expect(engine.clipboard, 'https://b.example/x?id=2');
    expect(find.text('Link copied, without tracking tags'), findsOneWidget);

    await engine.emit('onContextMenu', tab, {
      'link': 'https://b.example/y',
      'type': 'none',
    });
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open in background tab'));
    await tester.pumpAndSettle();
    expect(browser.tabs.length, 2);
    expect(browser.active!.id, tab, reason: 'stays on the current tab');
    final opened = engine.calls.lastWhere((c) => c.method == 'newTab');
    expect((opened.arguments as Map)['select'], false);
    expect((opened.arguments as Map)['url'], 'https://b.example/y');

    // Ctrl+L focuses the address bar; back leaves it.
    await engine.key('address');
    await tester.pump();
    final bar = tester.widget<TextField>(find.byType(TextField).first);
    expect(bar.focusNode!.hasFocus, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(browser.tabs.length, 2, reason: 'back only left the address bar');

    // Pull to reload.
    await engine.emit('onPull', -1, 0.5);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await engine.emit('onPullRelease', -1, true);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(engine.calls.last.method, 'reload');
    expect(
      engine.calls.where((c) => c.method == 'setPullDistance').first.arguments,
      {'dp': 120},
    );
  });
}
