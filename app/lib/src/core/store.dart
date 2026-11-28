// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart';

import 'native.dart';

class Visit {
  Visit(this.id, this.url, this.title, this.query, this.time);
  final int id;
  final String url;
  final String title;
  final String? query;
  final DateTime time;

  factory Visit.fromJson(Map<String, dynamic> j) => Visit(
    j['id'] as int,
    j['url'] as String,
    j['title'] as String,
    j['query'] as String?,
    DateTime.fromMillisecondsSinceEpoch((j['time'] as int) * 1000),
  );

  String get label =>
      query != null ? 'Startpage: $query' : (title.isEmpty ? url : title);
}

class Bookmark {
  Bookmark(this.id, this.url, this.title, this.query);
  final int id;
  final String url;
  final String title;
  final String? query;

  factory Bookmark.fromJson(Map<String, dynamic> j) => Bookmark(
    j['id'] as int,
    j['url'] as String,
    j['title'] as String,
    j['query'] as String?,
  );

  String get label =>
      title.isNotEmpty ? title : (query != null ? 'Startpage: $query' : url);
}

/// A normal tab saved for session restore or the recently closed list.
class SavedTab {
  SavedTab(this.url, this.title, {this.state = '', this.closed});
  final String url;
  final String title;

  /// The engine's opaque session state (back/forward history, scroll).
  final String state;
  final DateTime? closed;

  factory SavedTab.fromJson(Map<String, dynamic> j) => SavedTab(
    j['url'] as String? ?? '',
    j['title'] as String? ?? '',
    state: j['state'] as String? ?? '',
    closed: (j['closed'] as int? ?? 0) == 0
        ? null
        : DateTime.fromMillisecondsSinceEpoch((j['closed'] as int) * 1000),
  );

  Map<String, Object?> toJson() => {
    'url': url,
    'title': title,
    if (state.isNotEmpty) 'state': state,
  };

  String get label => title.isNotEmpty ? title : url;
}

/// An address-bar suggestion from history or bookmarks.
class Suggestion {
  Suggestion(this.url, this.title, this.query, this.bookmarked, this.visits);
  final String url;
  final String title;
  final String? query;
  final bool bookmarked;
  final int visits;

  factory Suggestion.fromJson(Map<String, dynamic> j) => Suggestion(
    j['url'] as String,
    j['title'] as String? ?? '',
    j['query'] as String?,
    j['bookmarked'] as bool? ?? false,
    j['visits'] as int? ?? 0,
  );

  String get label => query ?? (title.isNotEmpty ? title : url);
}

/// A tile on the new tab page.
class Tile {
  Tile(this.url, this.title, this.pinned);
  final String url;
  final String title;
  final bool pinned;

  factory Tile.fromJson(Map<String, dynamic> j) => Tile(
    j['url'] as String,
    j['title'] as String? ?? '',
    j['pinned'] as bool? ?? false,
  );
}

/// Saved open tabs and recently closed tabs (newest first).
class SavedTabs {
  SavedTabs(this.open, this.selected, this.closed);
  final List<SavedTab> open;
  final int selected;
  final List<SavedTab> closed;
}

/// Typed access to the encrypted store in the Rust core (history, bookmarks,
/// settings, per-site settings, saved tabs). The store key comes from the Android
/// Keystore (DeviceKeys.kt) and is handed straight to Rust.
class Store {
  Store(this._core);
  final NativeCore _core;

  /// Opens the store on the device. Returns null if the native core or the
  /// Keystore isn't available (e.g. widget tests).
  static Future<Store?> openOnDevice() async {
    const keys = MethodChannel('bacchus/keys');
    try {
      final dir = await keys.invokeMethod<String>('filesDir');
      final key = await keys.invokeMethod<String>('storeKey');
      final core = NativeCore.load();
      core.call('store.open', {'path': '$dir/bacchus-store.bin', 'key': key});
      return Store(core);
    } on Object {
      return null;
    }
  }

  /// Opens a store file with an explicit key (host tests).
  static Store openWith(NativeCore core, String path, String keyHex) {
    core.call('store.open', {'path': path, 'key': keyHex});
    return Store(core);
  }

  int visit(String url, String title, {String? query}) =>
      _core.call('store.visit', {'url': url, 'title': title, 'query': query})
          as int;

  List<Visit> history({String? search, int limit = 500}) =>
      (_core.call('store.history', {'search': search, 'limit': limit}) as List)
          .map((e) => Visit.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();

  void deleteVisit(int id) => _core.call('store.delete_visit', {'id': id});
  int pruneHistory(int days) =>
      _core.call('store.prune_history', {'days': days}) as int;
  void clearHistory() => _core.call('store.clear_history');

  int addBookmark(String url, String title, {String? query}) => _core.call(
    'store.add_bookmark',
    {'url': url, 'title': title, 'query': query},
  ) as int;
  void renameBookmark(int id, String title) =>
      _core.call('store.rename_bookmark', {'id': id, 'title': title});
  void removeBookmark(int id) =>
      _core.call('store.remove_bookmark', {'id': id});
  List<Bookmark> bookmarks() => (_core.call('store.bookmarks') as List)
      .map((e) => Bookmark.fromJson(Map<String, dynamic>.from(e as Map)))
      .toList();
  Bookmark? findBookmark(String url) {
    final b = _core.call('store.find_bookmark', {'url': url});
    return b == null
        ? null
        : Bookmark.fromJson(Map<String, dynamic>.from(b as Map));
  }

  void clearBookmarks() => _core.call('store.clear_bookmarks');
  String exportBookmarksHtml() =>
      _core.call('store.export_bookmarks_html') as String;
  int importBookmarksHtml(String html) =>
      _core.call('store.import_bookmarks_html', {'html': html}) as int;

  Map<String, String> settings() =>
      Map<String, String>.from(_core.call('store.settings') as Map);
  void setSetting(String key, String? value) =>
      _core.call('store.set_setting', {'key': key, 'value': value});

  Map<String, dynamic> site(String site) => Map<String, dynamic>.from(
    _core.call('store.site', {'site': site}) as Map,
  );
  Map<String, Map<String, dynamic>> sites() =>
      (_core.call('store.sites') as Map).map(
        (k, v) => MapEntry(k as String, Map<String, dynamic>.from(v as Map)),
      );
  void setSite(String site, Map<String, dynamic> settings) =>
      _core.call('store.set_site', {'site': site, 'settings': settings});
  void setPopupRule(String site, String rule) =>
      _core.call('store.set_popup_rule', {'site': site, 'rule': rule});
  void clearSites() => _core.call('store.clear_sites');
  SavedTabs tabs() {
    final m = Map<String, dynamic>.from(_core.call('store.tabs') as Map);
    List<SavedTab> list(String k) => [
      for (final t in (m[k] as List? ?? const []))
        SavedTab.fromJson(Map<String, dynamic>.from(t as Map)),
    ];
    return SavedTabs(
      list('open'),
      (m['selected'] as int?) ?? 0,
      list('closed'),
    );
  }

  void setOpenTabs(List<SavedTab> open, int selected) =>
      _core.call('store.set_open_tabs', {
        'open': [for (final t in open) t.toJson()],
        'selected': selected,
      });
  void addClosedTab(SavedTab tab) =>
      _core.call('store.add_closed_tab', {'tab': tab.toJson()});
  SavedTab takeClosedTab(int index) => SavedTab.fromJson(
    Map<String, dynamic>.from(
      _core.call('store.take_closed_tab', {'index': index}) as Map,
    ),
  );
  void clearTabs() => _core.call('store.clear_tabs');
  void clearClosedTabs() => _core.call('store.clear_closed_tabs');
  void wipe() => _core.call('store.wipe');

  /// Ranked on the phone by frecency; nothing is sent anywhere.
  List<Suggestion> suggest(String input, {int limit = 5}) =>
      (_core.call('store.suggest', {'input': input, 'limit': limit}) as List)
          .map((e) => Suggestion.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();

  /// Inline completion ("y" → "youtube.com"), or null.
  String? complete(String input) =>
      _core.call('store.complete', {'input': input}) as String?;

  List<Tile> topSites({int limit = 8}) =>
      (_core.call('store.top_sites', {'limit': limit}) as List)
          .map((e) => Tile.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
  void pinTile(String url, String title, {int? index}) => _core.call(
    'store.pin_tile',
    {'url': url, 'title': title, 'index': index},
  );
  void unpinTile(String url) => _core.call('store.unpin_tile', {'url': url});
  void removeTile(String url) => _core.call('store.remove_tile', {'url': url});
  void restoreTiles() => _core.call('store.restore_tiles');
}
