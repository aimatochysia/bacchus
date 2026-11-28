// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'core/store.dart';
import 'url_input.dart';

/// What the user chose on the popup chip.
enum PopupChoice { trustSite, allowOnce, deny, block }

/// Remembered per-site popup decision.
enum SitePopupRule { ask, allow, block }

/// Per-site popup memory (docs/PLAN.md section 3.2), saved in the encrypted
/// site settings when a store is given.
class PopupPolicy {
  PopupPolicy([this._store]) {
    try {
      _store?.sites().forEach((site, s) {
        final rule = SitePopupRule.values.asNameMap()[s['popups']];
        if (rule != null && rule != SitePopupRule.ask) _rules[site] = rule;
      });
    } on Object {
      // Start empty if the store can't be read.
    }
  }

  final Store? _store;
  final Map<String, SitePopupRule> _rules = {};

  SitePopupRule ruleFor(String openerUrl) =>
      _rules[siteKey(openerUrl)] ?? SitePopupRule.ask;

  void _remember(String key, SitePopupRule rule) {
    if (rule == SitePopupRule.ask) {
      _rules.remove(key);
    } else {
      _rules[key] = rule;
    }
    try {
      _store?.setPopupRule(key, rule.name);
    } on Object {
      // Remembered for this session only.
    }
  }

  /// Records the choice. Returns true if the popup should be opened.
  bool apply(String openerUrl, PopupChoice choice) {
    final key = siteKey(openerUrl);
    switch (choice) {
      case PopupChoice.trustSite:
        _remember(key, SitePopupRule.allow);
        return true;
      case PopupChoice.allowOnce:
        return true;
      case PopupChoice.deny:
        return false;
      case PopupChoice.block:
        _remember(key, SitePopupRule.block);
        return false;
    }
  }

  void forget(String site) => _remember(siteKey(site), SitePopupRule.ask);

  /// Forgets every rule in memory (after the store was wiped).
  void clear() => _rules.clear();

  Map<String, SitePopupRule> get rules => Map.unmodifiable(_rules);
}
