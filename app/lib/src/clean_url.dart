// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Tracking tags taken out of an address before it is copied or shared.
/// The same list as Shields (assets/extensions/shields/background.js), so a
/// copied address is what Bacchus itself would load.
const stripParams = {
  'fbclid', 'gclid', 'gclsrc', 'dclid', 'gbraid', 'wbraid', 'msclkid', //
  'yclid', 'twclid', 'ttclid', 'igshid', 'igsh', 'li_fat_id', 'mc_cid',
  'mc_eid', '_hsenc', '_hsmi', '__hssc', '__hstc', '__hsfp',
  'hsctatracking', 'mkt_tok', 'oly_anon_id', 'oly_enc_id', 's_cid',
  'vero_id', 'vero_conv', 'wickedid', 'rb_clickid', '__s', '_openstat',
  'epik', 'srsltid', 'ref_src', 'spm', '_ga', '_gl', 'mtm_campaign',
  'mtm_source', 'mtm_medium', 'pk_campaign', 'pk_source', 'pk_medium',
};

const _stripPrefix = ['utm_'];

/// Share-link trackers that are ordinary words elsewhere: only on these sites.
final _stripOn = {
  'si': RegExp(r'(^|\.)(youtube\.com|youtu\.be|spotify\.com)$'),
  'feature': RegExp(r'(^|\.)(youtube\.com|youtu\.be)$'),
};

/// [url] without tracking tags. Everything else, including how the rest of
/// the address is written, stays exactly as it was.
String cleanUrl(String url) {
  final hash = url.indexOf('#');
  final q = url.indexOf('?');
  // A "?" after the "#" is part of the fragment, not a query.
  if (q < 0 || (hash >= 0 && hash < q)) return url;
  final query = url.substring(q + 1, hash < 0 ? url.length : hash);
  final fragment = hash < 0 ? '' : url.substring(hash);
  final host = (Uri.tryParse(url)?.host ?? '').toLowerCase();
  final kept = <String>[];
  var changed = false;
  for (final part in query.split('&')) {
    if (part.isEmpty) {
      changed = true;
      continue;
    }
    final eq = part.indexOf('=');
    final raw = eq < 0 ? part : part.substring(0, eq);
    String key;
    try {
      key = Uri.decodeQueryComponent(raw).toLowerCase();
    } on Object {
      key = raw.toLowerCase();
    }
    final only = _stripOn[key];
    final strip = only != null
        ? only.hasMatch(host)
        : stripParams.contains(key) || _stripPrefix.any(key.startsWith);
    if (strip) {
      changed = true;
    } else {
      kept.add(part);
    }
  }
  if (!changed) return url;
  final base = url.substring(0, q);
  return kept.isEmpty ? '$base$fragment' : '$base?${kept.join('&')}$fragment';
}
