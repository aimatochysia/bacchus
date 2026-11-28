// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Filter lists. A snapshot of each is bundled in lists/ at build time
// (.github/workflows), so blocking works from the first start; updates are
// fetched from the URL every few days. Keep in sync with tool/fetch_lists.sh.
// `trusted` lists (uBO's own) may use uBO's trusted scriptlets.
"use strict";
const SHIELDS_LISTS = [
  { id: "easylist", name: "EasyList", url: "https://easylist.to/easylist/easylist.txt" },
  { id: "easyprivacy", name: "EasyPrivacy", url: "https://easylist.to/easylist/easyprivacy.txt" },
  { id: "ubo-filters", trusted: true, name: "uBlock filters", url: "https://ublockorigin.github.io/uAssets/filters/filters.txt" },
  { id: "ubo-privacy", trusted: true, name: "uBlock filters – Privacy", url: "https://ublockorigin.github.io/uAssets/filters/privacy.txt" },
  { id: "ubo-badware", trusted: true, name: "uBlock filters – Badware risks", url: "https://ublockorigin.github.io/uAssets/filters/badware.txt" },
  { id: "ubo-quick-fixes", trusted: true, name: "uBlock filters – Quick fixes", url: "https://ublockorigin.github.io/uAssets/filters/quick-fixes.txt" },
  { id: "ubo-unbreak", trusted: true, name: "uBlock filters – Unbreak", url: "https://ublockorigin.github.io/uAssets/filters/unbreak.txt" },
  { id: "ubo-cookies", trusted: true, name: "uBlock filters – Cookie notices", url: "https://ublockorigin.github.io/uAssets/filters/annoyances-cookies.txt" },
  { id: "easylist-cookie", name: "EasyList Cookie", url: "https://secure.fanboy.co.nz/fanboy-cookiemonster.txt" },
  { id: "adguard-url-tracking", name: "AdGuard URL Tracking", url: "https://filters.adtidy.org/extension/ublock/filters/17.txt" },
  { id: "peter-lowe", name: "Peter Lowe's list", url: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=hosts&showintro=0&mimetype=plaintext" },
];
