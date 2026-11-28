// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:material_ui/material_ui.dart';

import 'app_settings.dart';
import 'core/store.dart';

/// Suggestions and inline completion for the address bar. Both come from
/// history and bookmarks in the Rust store, ranked on the phone; nothing is
/// sent to a search engine while typing.
class AddressSuggest extends ChangeNotifier {
  AddressSuggest({
    required this.controller,
    required this.focus,
    required this.store,
    required this.settings,
  }) {
    controller.addListener(_onChange);
    focus.addListener(_onFocus);
  }

  final TextEditingController controller;
  final FocusNode focus;
  final Store? store;
  final AppSettings settings;

  List<Suggestion> _items = const [];
  String _typed = '';
  TextEditingValue _last = TextEditingValue.empty;
  bool _applying = false;

  /// Suggestions for what was typed, best first.
  List<Suggestion> get items => _items;

  /// What the user typed, without the inline completion.
  String get typed => _typed;

  /// Whether the panel should show (the bar has focus and the user typed).
  bool get active => focus.hasFocus && _typed.trim().isNotEmpty;

  void _onFocus() {
    // A fresh start each time: the bar shows the page address, selected.
    _last = controller.value;
    _typed = '';
    _items = const [];
    notifyListeners();
  }

  void _onChange() {
    if (_applying || !focus.hasFocus) return;
    final v = controller.value;
    if (v.text == _last.text) {
      _last = v; // Only the selection moved.
      return;
    }
    // Typing forward at the end, not deleting: a deletion either removed
    // the selected text (e.g. the completion) or shortened the text.
    final sel = _last.selection;
    final deleted = sel.isValid && !sel.isCollapsed
        ? v.text == _last.text.replaceRange(sel.start, sel.end, '')
        : v.text.length < _last.text.length;
    final grew =
        !deleted && v.selection.isCollapsed && v.selection.end == v.text.length;
    _last = v;
    _typed = v.text;
    final s = store;
    if (s == null || _typed.trim().isEmpty) {
      _items = const [];
      notifyListeners();
      return;
    }
    try {
      _items = s.suggest(_typed, limit: settings.suggestionCount);
    } on Object {
      _items = const [];
    }
    // Fill in the best match only while typing forward, so deleting the
    // completion (or a letter) never brings it straight back.
    if (grew && settings.inlineComplete && !v.isComposingRangeValid) {
      String? full;
      try {
        full = s.complete(_typed);
      } on Object {
        full = null;
      }
      if (full != null &&
          full.length > _typed.length &&
          full.toLowerCase().startsWith(_typed.toLowerCase())) {
        final text = _typed + full.substring(_typed.length);
        _applying = true;
        controller.value = TextEditingValue(
          text: text,
          selection: TextSelection(
            baseOffset: _typed.length,
            extentOffset: text.length,
          ),
        );
        _applying = false;
        _last = controller.value;
      }
    }
    notifyListeners();
  }

  @override
  void dispose() {
    controller.removeListener(_onChange);
    focus.removeListener(_onFocus);
    super.dispose();
  }
}

/// The list under the address bar.
class SuggestionList extends StatelessWidget {
  const SuggestionList({
    super.key,
    required this.suggest,
    required this.searchLabel,
    required this.onOpen,
    required this.onSearch,
  });

  final AddressSuggest suggest;
  final String searchLabel;
  final void Function(Suggestion s) onOpen;
  final ValueChanged<String> onSearch;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final typed = suggest.typed.trim();
    return Material(
      elevation: 3,
      color: scheme.surfaceContainer,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final s in suggest.items)
            ListTile(
              dense: true,
              leading: Icon(
                s.query != null
                    ? Icons.search
                    : (s.bookmarked ? Icons.bookmark_outline : Icons.history),
                size: 20,
              ),
              title: Text(
                s.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: s.query != null
                  ? const Text('Earlier search', maxLines: 1)
                  : Text(
                      _short(s.url),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
              onTap: () => onOpen(s),
            ),
          ListTile(
            dense: true,
            leading: const Icon(Icons.travel_explore, size: 20),
            title: Text(
              '$searchLabel: $typed',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => onSearch(typed),
          ),
        ],
      ),
    );
  }

  static String _short(String url) {
    var u = url;
    for (final p in ['https://', 'http://']) {
      if (u.startsWith(p)) u = u.substring(p.length);
    }
    if (u.startsWith('www.')) u = u.substring(4);
    return u.endsWith('/') ? u.substring(0, u.length - 1) : u;
  }
}
