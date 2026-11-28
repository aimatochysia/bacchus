// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

enum SearchEngine {
  startpage('Startpage', 'https://www.startpage.com/'),
  duckduckgo('DuckDuckGo', 'https://duckduckgo.com/'),
  brave('Brave Search', 'https://search.brave.com/'),
  mojeek('Mojeek', 'https://www.mojeek.com/');

  const SearchEngine(this.label, this.home);
  final String label;
  final String home;

  static SearchEngine byName(String? name) => SearchEngine.values.firstWhere(
    (e) => e.name == name,
    orElse: () => SearchEngine.startpage,
  );
}

/// Where to go for a search. For Startpage with POST (the default), the URL is
/// a tiny local page that submits the query as a form, so the search terms
/// never appear in any URL, Referer header or the engine's session history
/// (docs/PLAN.md 3.6).
String searchUrl(
  SearchEngine engine,
  String query, {
  bool startpagePost = true,
}) {
  final q = Uri.encodeQueryComponent(query);
  switch (engine) {
    case SearchEngine.startpage:
      return startpagePost
          ? startpagePostPage(query)
          : 'https://www.startpage.com/sp/search?query=$q';
    case SearchEngine.duckduckgo:
      return 'https://duckduckgo.com/?q=$q';
    case SearchEngine.brave:
      return 'https://search.brave.com/search?q=$q';
    case SearchEngine.mojeek:
      return 'https://www.mojeek.com/search?q=$q';
  }
}

String _htmlAttr(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

/// A data: page that POSTs [query] to Startpage. Going "back" onto it skips
/// over it instead of re-submitting.
String startpagePostPage(String query) {
  final html =
      '<!doctype html><meta charset="utf-8"><meta name="referrer" content="no-referrer">'
      '<form id="f" method="post" action="https://www.startpage.com/sp/search">'
      '<input type="hidden" name="query" value="${_htmlAttr(query)}"></form>'
      '<script>var n=performance.getEntriesByType("navigation")[0];'
      'if(n&&n.type==="back_forward"){history.back()}else{document.getElementById("f").submit()}'
      '</script>';
  return Uri.dataFromString(
    html,
    mimeType: 'text/html',
    encoding: utf8,
    base64: true,
  ).toString();
}
