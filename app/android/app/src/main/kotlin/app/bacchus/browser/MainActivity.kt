// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import android.app.Activity
import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var browser: BrowserChannel? = null
    private var pendingSave: Pair<String, MethodChannel.Result>? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val runtime = BacchusRuntime.get(applicationContext)
        val channel = BrowserChannel(flutterEngine.dartExecutor.binaryMessenger, runtime)
        browser = channel
        flutterEngine.platformViewsController.registry.registerViewFactory(
            GeckoViewFactory.VIEW_TYPE,
            GeckoViewFactory(channel),
        )
        // Saving text files (e.g. the self-test report) through the system
        // file picker, so the user chooses where it goes. No storage permission.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "bacchus/files")
            .setMethodCallHandler { call, result ->
                if (call.method != "saveText") return@setMethodCallHandler result.notImplemented()
                val name = call.argument<String>("name") ?: "bacchus.txt"
                val text = call.argument<String>("text") ?: ""
                pendingSave?.second?.error("superseded", "another save started", null)
                pendingSave = text to result
                val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE)
                    .setType("text/plain")
                    .putExtra(Intent.EXTRA_TITLE, name)
                @Suppress("DEPRECATION")
                startActivityForResult(intent, REQUEST_SAVE)
            }
    }

    @Deprecated("Activity result API is not available on FlutterActivity")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_SAVE) return
        val (text, result) = pendingSave ?: return
        pendingSave = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(false)
            return
        }
        try {
            contentResolver.openOutputStream(uri)?.use { it.write(text.toByteArray()) }
            result.success(true)
        } catch (e: Exception) {
            result.error("write_failed", e.message, null)
        }
    }

    override fun onDestroy() {
        browser?.close()
        browser = null
        super.onDestroy()
    }

    companion object {
        private const val REQUEST_SAVE = 4201
    }
}
