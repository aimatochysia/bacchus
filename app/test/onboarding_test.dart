// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:bacchus/src/app_settings.dart';
import 'package:bacchus/src/licenses.dart';
import 'package:bacchus/src/onboarding.dart';
import 'package:bacchus/src/search.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('onboarding walks three pages and picks a search engine', (
    tester,
  ) async {
    final s = AppSettings();
    await tester.pumpWidget(MaterialApp(home: OnboardingScreen(settings: s)));
    expect(find.text('Welcome to Bacchus'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Your passwords, encrypted'), findsOneWidget);
    expect(
      find.text('The vault is not available on this device.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Pick a search engine'), findsOneWidget);
    expect(s.searchEngine, SearchEngine.startpage);
    await tester.tap(find.byKey(const ValueKey('engine_mojeek')));
    await tester.pump();
    expect(s.searchEngine, SearchEngine.mojeek);
    expect(s.onboarded, isFalse);
    await tester.tap(find.text('Start browsing'));
    expect(s.onboarded, isTrue);
  });

  testWidgets('skip finishes onboarding', (tester) async {
    final s = AppSettings();
    await tester.pumpWidget(MaterialApp(home: OnboardingScreen(settings: s)));
    await tester.tap(find.text('Skip'));
    expect(s.onboarded, isTrue);
    expect(s.searchEngine, SearchEngine.startpage);
  });

  test(
    'licenses include the engine, extensions and every Rust crate',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      registerLicenses();
      final entries = await LicenseRegistry.licenses.toList();
      final names = entries.expand((e) => e.packages).toSet();
      for (final n in [
        'Bacchus',
        'Mozilla GeckoView',
        'adblock-rust',
        'Dark Reader',
        'adblock',
        'argon2',
      ]) {
        expect(names, contains(n));
      }
      final dark = entries.firstWhere(
        (e) => e.packages.contains('Dark Reader'),
      );
      expect(dark.paragraphs.map((p) => p.text).join(' '), contains('MIT'));
    },
  );
}
