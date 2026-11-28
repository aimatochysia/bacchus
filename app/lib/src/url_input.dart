// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What the address bar should do with the typed text.
sealed class AddressInput {
  const AddressInput();
}

/// Load this URL.
class GoTo extends AddressInput {
  const GoTo(this.url);
  final String url;
}

/// Search for this text.
class Search extends AddressInput {
  const Search(this.query);
  final String query;
}

/// Anything that looks like an address is loaded directly (https added when no
/// scheme is given). Everything else is a search.
AddressInput classifyInput(String input) {
  final text = input.trim();
  final hasScheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(text);
  if (hasScheme || text.startsWith('about:')) return GoTo(text);
  final looksLikeHost =
      text.isNotEmpty &&
      !text.contains(' ') &&
      (RegExp(r'^[^/\s]+\.[a-zA-Z]{2,}(:\d+)?(/.*)?$').hasMatch(text) ||
          RegExp(r'^localhost(:\d+)?(/.*)?$').hasMatch(text) ||
          RegExp(r'^\d{1,3}(\.\d{1,3}){3}(:\d+)?(/.*)?$').hasMatch(text));
  if (looksLikeHost) return GoTo('https://$text');
  return Search(text);
}

/// The site a per-site decision is remembered for: scheme + host, with a
/// leading `www.` dropped.
String siteKey(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) return url;
  final host = uri.host.startsWith('www.') ? uri.host.substring(4) : uri.host;
  return '${uri.scheme}://$host';
}

/// Text to show in the address bar for [url]: nothing for internal data: pages.
String displayUrl(String url, {String? query}) {
  if (query != null) return query;
  if (url.startsWith('data:') || url == 'about:blank') return '';
  return url;
}
