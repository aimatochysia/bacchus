// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Turns what the user typed in the address bar into a URL to load.
///
/// Anything that looks like an address is loaded directly (upgraded to
/// https if no scheme is given). Everything else is a Startpage search.
String resolveInput(String input) {
  final text = input.trim();
  if (text.isEmpty) return startpageHome;

  final hasScheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(text);
  if (hasScheme || text.startsWith('about:')) return text;

  final looksLikeHost =
      !text.contains(' ') &&
      (RegExp(r'^[^/\s]+\.[a-zA-Z]{2,}(:\d+)?(/.*)?$').hasMatch(text) ||
          RegExp(r'^localhost(:\d+)?(/.*)?$').hasMatch(text) ||
          RegExp(r'^\d{1,3}(\.\d{1,3}){3}(:\d+)?(/.*)?$').hasMatch(text));
  if (looksLikeHost) return 'https://$text';

  return startpageSearchUrl(text);
}

const startpageHome = 'https://www.startpage.com/';

/// M0 uses a GET search URL. M1 switches to a POST form submission so the
/// query never appears in the URL (docs/PLAN.md section 3.6).
String startpageSearchUrl(String query) =>
    'https://www.startpage.com/sp/search?query=${Uri.encodeQueryComponent(query)}';

/// The site a popup decision is remembered for: scheme + host, with a leading
/// `www.` dropped. (eTLD+1 grouping comes with the Rust site-settings store.)
String siteKey(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) return url;
  final host = uri.host.startsWith('www.') ? uri.host.substring(4) : uri.host;
  return '${uri.scheme}://$host';
}
