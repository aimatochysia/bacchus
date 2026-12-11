// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'src/app_lock.dart';
import 'src/app_settings.dart';
import 'src/browser_screen.dart';
import 'src/core/native.dart';
import 'src/core/store.dart';
import 'src/core/vault.dart';
import 'src/licenses.dart';
import 'src/lock_screen.dart';
import 'src/onboarding.dart';
import 'src/safety.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerLicenses();
  final store = await Store.openOnDevice();
  final safety = await Safety.openOnDevice();
  NativeCore? core;
  VaultService? vault;
  try {
    core = NativeCore.load();
    final dir = await const MethodChannel('bacchus/keys')
        .invokeMethod<String>('filesDir');
    vault = VaultService(core, '$dir/vault.bchv')..refresh();
  } on Object {
    core = null;
  }
  final settings = AppSettings(store);
  runApp(
    BacchusApp(
      store: store,
      safety: safety,
      settings: settings,
      vault: vault,
      lock: AppLock(settings, core),
    ),
  );
}

class BacchusApp extends StatefulWidget {
  const BacchusApp({
    super.key,
    this.store,
    this.safety,
    required this.settings,
    this.vault,
    required this.lock,
  });

  final Store? store;
  final Safety? safety;
  final AppSettings settings;
  final VaultService? vault;
  final AppLock lock;

  @override
  State<BacchusApp> createState() => _BacchusAppState();
}

class _BacchusAppState extends State<BacchusApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _look = _lookKey();
    widget.settings.addListener(_onSettings);
  }

  String _look = '';
  String _lookKey() => '${widget.settings.accent}/${widget.settings.themeMode}';

  /// Rebuilds the app's theme only when the look changed, not on every
  /// setting.
  void _onSettings() {
    final k = _lookKey();
    if (k != _look) setState(() => _look = k);
  }

  @override
  void dispose() {
    widget.settings.removeListener(_onSettings);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      widget.lock.onBackground();
      widget.vault?.onBackground();
    } else if (state == AppLifecycleState.resumed) {
      widget.lock.onResume();
      widget.vault?.onResume();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Theme mode and accent colour come from Settings, Look.
    final s = widget.settings;
    final seed = Color(s.accent);
    return MaterialApp(
      title: 'Bacchus',
      debugShowCheckedModeBanner: false,
      themeMode: switch (s.themeMode) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      },
      theme: ThemeData(colorSchemeSeed: seed, brightness: Brightness.light),
      darkTheme: ThemeData(colorSchemeSeed: seed, brightness: Brightness.dark),
      home: ListenableBuilder(
        listenable: Listenable.merge([widget.lock, widget.settings]),
        builder: (context, _) => Stack(
          children: [
            BrowserScreen(
              store: widget.store,
              safety: widget.safety,
              settings: widget.settings,
              vault: widget.vault,
              lock: widget.lock,
            ),
            if (!widget.settings.onboarded)
              Positioned.fill(
                child: OnboardingScreen(
                  settings: widget.settings,
                  vault: widget.vault,
                ),
              )
            else if (widget.lock.needsSetup)
              Positioned.fill(
                child: SetPinScreen(lock: widget.lock, firstRun: true),
              )
            else if (widget.lock.locked)
              Positioned.fill(child: LockScreen(lock: widget.lock)),
          ],
        ),
      ),
    );
  }
}
