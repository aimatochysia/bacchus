// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var browser: BrowserChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val runtime = BacchusRuntime.get(applicationContext)
        val channel = BrowserChannel(flutterEngine.dartExecutor.binaryMessenger, runtime)
        browser = channel
        flutterEngine.platformViewsController.registry.registerViewFactory(
            GeckoViewFactory.VIEW_TYPE,
            GeckoViewFactory(channel),
        )
    }

    override fun onDestroy() {
        browser?.close()
        browser = null
        super.onDestroy()
    }
}
