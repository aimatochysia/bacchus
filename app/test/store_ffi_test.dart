// Runs against the real Rust core built for the host:
//   cargo build -p bacchus-core --release   (in core/)
// Skipped when the library isn't there.

import 'dart:io';

import 'package:bacchus/src/app_settings.dart';
import 'package:bacchus/src/core/native.dart';
import 'package:bacchus/src/core/store.dart';
import 'package:bacchus/src/popup_policy.dart';
import 'package:bacchus/src/search.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final lib = File('../core/target/release/libbacchus_core.so');
  // CI always builds it, so a missing library fails there instead of skipping.
  final skip = lib.existsSync() || Platform.environment['CI'] == 'true'
      ? false
      : 'host libbacchus_core.so not built';

  test('encrypted store through FFI', () {
    final core = NativeCore.load(path: lib.absolute.path);
    final dir = Directory.systemTemp.createTempSync('bacchus');
    addTearDown(() {
      core.call('store.close');
      dir.deleteSync(recursive: true);
    });
    final key = core.call('core.new_key') as String;
    final path = '${dir.path}/s.bin';
    var store = Store.openWith(core, path, key);

    store.visit('https://a.com/', 'A');
    store.visit(
      'https://www.startpage.com/sp/search',
      'Startpage',
      query: 'cake',
    );
    final h = store.history();
    expect(h.first.label, 'Startpage: cake');
    expect(h.map((v) => v.url), contains('https://a.com/'));
    expect(store.history(search: 'cake').length, 1);

    final id = store.addBookmark('https://b.com/', 'B');
    expect(store.bookmarks().single.id, id);
    expect(store.exportBookmarksHtml(), contains('https://b.com/'));

    // Settings and popup rules survive reopening.
    final s = AppSettings(store)
      ..searchEngine = SearchEngine.mojeek
      ..historyDays = 7;
    PopupPolicy(store).apply('https://www.ads.example/x', PopupChoice.block);
    core.call('store.close');
    store = Store.openWith(core, path, key);
    expect(AppSettings(store).searchEngine, SearchEngine.mojeek);
    expect(AppSettings(store).historyDays, 7);
    expect(
      PopupPolicy(store).ruleFor('https://ads.example/'),
      SitePopupRule.block,
    );
    s.dispose();

    // The file is not readable as plain text.
    final raw = File(path).readAsBytesSync();
    expect(String.fromCharCodes(raw).contains('cake'), isFalse);

    // Wrong key is refused.
    core.call('store.close');
    final other = core.call('core.new_key') as String;
    expect(() => Store.openWith(core, path, other), throwsA(isA<CoreError>()));
    store = Store.openWith(core, path, key);
  }, skip: skip);
}
