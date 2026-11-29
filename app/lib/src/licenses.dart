// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Adds the engine, extensions, Rust crates and filter lists to Flutter's
/// license page (Settings → About → Open-source licenses). Flutter's own
/// packages are added by the framework. See THIRD_PARTY_LICENSES.md.
void registerLicenses([AssetBundle? bundle]) {
  final b = bundle ?? rootBundle;
  LicenseRegistry.addLicense(() async* {
    final mpl = await b.loadString('assets/licenses/MPL-2.0.txt');
    yield LicenseEntryWithLineBreaks(['Bacchus'], mpl);
    yield LicenseEntryWithLineBreaks(
      ['Mozilla GeckoView'],
      'Bacchus is built on Mozilla GeckoView. It is not Firefox and is not made by Mozilla.\n\n$mpl',
    );
    yield LicenseEntryWithLineBreaks([
      'adblock-rust',
    ], 'Copyright Brave Software.\n\n$mpl');
    yield const LicenseEntryWithLineBreaks(['uBlock Origin'], _ubo);
    yield LicenseEntryWithLineBreaks([
      'Dark Reader',
    ], await b.loadString('assets/extensions/dark/LICENSE-darkreader.txt'));
    yield LicenseEntryWithLineBreaks([
      'Readability (Mozilla)',
    ], await b.loadString('assets/extensions/dark/LICENSE-readability.txt'));
    yield const LicenseEntryWithLineBreaks(['AndroidX Biometric'], _apache);
    yield const LicenseEntryWithLineBreaks(['Filter and safety lists'], _lists);
    final crates = await b.loadString('assets/licenses/crates.tsv');
    for (final line in crates.split('\n')) {
      final f = line.split('\t');
      if (f.length != 3) continue;
      yield LicenseEntryWithLineBreaks(
        [f[0]],
        'Rust crate ${f[0]} ${f[1]}\nLicense: ${f[2]}\nSource: https://crates.io/crates/${f[0]}',
      );
    }
  });
}

const _apache =
    'Copyright The Android Open Source Project.\n\n'
    'Licensed under the Apache License, Version 2.0. You may obtain a copy of the License at '
    'https://www.apache.org/licenses/LICENSE-2.0\n\n'
    'Unless required by applicable law or agreed to in writing, software distributed under the '
    'License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND.';

const _ubo =
    'Copyright Raymond Hill and contributors. https://github.com/gorhill/uBlock\n\n'
    'Bacchus bundles the official uBlock Origin release unmodified, as an optional blocking '
    'engine, and its scriptlets (generated from src/js/resources) in Bacchus Shields. Both are '
    'licensed under the GNU General Public License v3.0. The corresponding source is at '
    'https://github.com/gorhill/uBlock under the release tag, and the full license text is at '
    'https://www.gnu.org/licenses/gpl-3.0.html.';

const _lists =
    'Bacchus downloads these lists unmodified; each keeps its own license.\n\n'
    'EasyList, EasyPrivacy, EasyList Cookie: GPL-3.0-or-later or CC BY-SA 3.0 (easylist.to)\n'
    'uBlock filters: GPL-3.0 (github.com/uBlockOrigin/uAssets)\n'
    'AdGuard URL Tracking filter: GPL-3.0 (filters.adtidy.org)\n'
    "Peter Lowe's list: free to use (pgl.yoyo.org)\n"
    'URLhaus, MalwareBazaar: CC0 (abuse.ch)\n'
    'Phishing Army: CC BY-NC 4.0 (phishing.army)';
