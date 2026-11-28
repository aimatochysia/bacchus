// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:material_ui/material_ui.dart';

import 'src/browser_screen.dart';
import 'src/core/store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = await Store.openOnDevice();
  runApp(BacchusApp(store: store));
}

class BacchusApp extends StatelessWidget {
  const BacchusApp({super.key, this.store});

  final Store? store;

  static const _seed = Color(0xFF8E2BD6); // grape purple from the icon

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Bacchus',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: _seed, brightness: Brightness.light),
      darkTheme: ThemeData(colorSchemeSeed: _seed, brightness: Brightness.dark),
      home: BrowserScreen(store: store),
    );
  }
}
