// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'url_input.dart';

/// What the user chose on the popup chip.
enum PopupChoice { trustSite, allowOnce, deny, block }

/// Remembered per-site popup decision.
enum SitePopupRule { ask, allow, block }

/// Per-site popup memory (docs/PLAN.md section 3.2).
///
/// M0 keeps this in memory; it moves to the encrypted Rust site-settings store
/// in M2.
class PopupPolicy {
  final Map<String, SitePopupRule> _rules = {};

  SitePopupRule ruleFor(String openerUrl) =>
      _rules[siteKey(openerUrl)] ?? SitePopupRule.ask;

  /// Records the choice. Returns true if the popup should be opened.
  bool apply(String openerUrl, PopupChoice choice) {
    final key = siteKey(openerUrl);
    switch (choice) {
      case PopupChoice.trustSite:
        _rules[key] = SitePopupRule.allow;
        return true;
      case PopupChoice.allowOnce:
        return true;
      case PopupChoice.deny:
        return false;
      case PopupChoice.block:
        _rules[key] = SitePopupRule.block;
        return false;
    }
  }

  void forget(String openerUrl) => _rules.remove(siteKey(openerUrl));

  Map<String, SitePopupRule> get rules => Map.unmodifiable(_rules);
}
