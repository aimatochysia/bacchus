// Address-bar suggestions, inline completion and the blocked count, against
// the real Rust store (host build, see store_ffi_test.dart).

import 'dart:io';

import 'package:bacchus/src/address_suggest.dart';
import 'package:bacchus/src/app_settings.dart';
import 'package:bacchus/src/core/native.dart';
import 'package:bacchus/src/core/store.dart';
import 'package:bacchus/src/new_tab_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final lib = File('../core/target/release/libbacchus_core.so');
  final skip = lib.existsSync() || Platform.environment['CI'] == 'true'
      ? false
      : 'host libbacchus_core.so not built';

  late NativeCore core;
  late Directory dir;
  late Store store;

  setUp(() {
    core = NativeCore.load(path: lib.absolute.path);
    dir = Directory.systemTemp.createTempSync('bacchus');
    final key = core.call('core.new_key') as String;
    store = Store.openWith(core, '${dir.path}/s.bin', key);
  });
  tearDown(() {
    core.call('store.close');
    dir.deleteSync(recursive: true);
  });

  testWidgets('suggestions and inline completion', (tester) async {
    // Visits within 30 minutes merge, so a bookmark makes YouTube the top.
    store.visit('https://www.youtube.com/', 'YouTube');
    store.addBookmark('https://www.youtube.com/', 'YouTube');
    store.visit('https://www.youtube.com/watch?v=abc', 'A video');
    store.visit('https://yarn.example/', 'Yarn');
    store.addBookmark('https://bookmarked.example/', 'You will like this');

    final settings = AppSettings(store);
    final controller = TextEditingController(text: 'https://page.example/');
    final focus = FocusNode();
    final suggest = AddressSuggest(
      controller: controller,
      focus: focus,
      store: store,
      settings: settings,
    );
    addTearDown(() {
      suggest.dispose();
      settings.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: TextField(controller: controller, focusNode: focus),
        ),
      ),
    );
    expect(suggest.active, isFalse);
    await tester.tap(find.byType(TextField));
    await tester.pump();
    // The toolbar selects the whole address on tap.
    controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: controller.text.length,
    );
    expect(suggest.items, isEmpty, reason: 'nothing typed yet');

    controller.value = const TextEditingValue(
      text: 'y',
      selection: TextSelection.collapsed(offset: 1),
    );
    expect(controller.text, 'youtube.com');
    expect(controller.selection.start, 1);
    expect(controller.selection.end, 'youtube.com'.length);
    expect(suggest.typed, 'y');
    expect(suggest.active, isTrue);
    expect(suggest.items.first.url, 'https://www.youtube.com/');
    expect(suggest.items.length, lessThanOrEqualTo(3));

    // Deleting the completion leaves what was typed and doesn't refill it.
    controller.value = const TextEditingValue(
      text: 'y',
      selection: TextSelection.collapsed(offset: 1),
    );
    expect(controller.text, 'y');

    // A longer address, after a slash.
    controller.value = const TextEditingValue(
      text: 'youtube.com/w',
      selection: TextSelection.collapsed(offset: 13),
    );
    expect(controller.text, 'youtube.com/watch?v=abc');

    // Bookmarks and titles match too.
    controller.value = const TextEditingValue(
      text: 'you w',
      selection: TextSelection.collapsed(offset: 5),
    );
    expect(controller.text, 'you w', reason: 'no completion for a search');
    settings.suggestionCount = 5;
    controller.value = const TextEditingValue(
      text: 'you',
      selection: TextSelection.collapsed(offset: 3),
    );
    expect(
      suggest.items.map((s) => s.url),
      contains('https://bookmarked.example/'),
    );

    // Inline completion off.
    settings.inlineComplete = false;
    controller.value = const TextEditingValue(
      text: 'yo',
      selection: TextSelection.collapsed(offset: 2),
    );
    expect(controller.text, 'yo');
    expect(suggest.items, isNotEmpty);

    // Leaving the bar hides the list.
    focus.unfocus();
    await tester.pump();
    expect(suggest.active, isFalse);
  }, skip: skip != false);

  testWidgets('new tab page shows tiles and pins', (tester) async {
    store.visit('https://a.example/', 'Site A');
    store.visit('https://b.example/page', 'B page');
    store.addBookmark('https://c.example/', 'Site C');
    final settings = AppSettings(store);
    final blocked = BlockedToday(settings)..add(7);
    addTearDown(() {
      blocked.dispose();
      settings.dispose();
    });
    String? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NewTabPage(
            store: store,
            private: false,
            blocked: blocked,
            searchHint: 'Search',
            onSearch: () {},
            onOpen: (u) => opened = u,
          ),
        ),
      ),
    );
    expect(find.text('Site A'), findsOneWidget);
    expect(find.text('b.example'), findsOneWidget);
    expect(find.textContaining('blocked 7 trackers'), findsOneWidget);
    await tester.tap(find.text('Site A'));
    expect(opened, 'https://a.example/');

    // Pin a bookmark from the + tile.
    await tester.tap(find.text('Pin a bookmark'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Site C').last);
    await tester.pumpAndSettle();
    expect(store.topSites().first.url, 'https://c.example/');
    expect(store.topSites().first.pinned, isTrue);

    // Remove a tile.
    await tester.longPress(find.text('b.example'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.text('b.example'), findsNothing);
  }, skip: skip != false);

  test('blocked count is per day and survives a restart', () {
    var now = DateTime(2026, 11, 28, 10);
    final settings = AppSettings(store);
    final b = BlockedToday(settings, clock: () => now);
    b.add(3);
    b.add(2);
    expect(b.count, 5);
    b.flush();
    expect(BlockedToday(AppSettings(store), clock: () => now).count, 5);
    now = DateTime(2026, 11, 29, 1);
    expect(b.count, 0, reason: 'a new day starts from 0');
    expect(BlockedToday(AppSettings(store), clock: () => now).count, 0);
    b.add(1);
    b.clear();
    expect(b.count, 0);
    expect(settings.blockedToday, '');
  }, skip: skip);
}
