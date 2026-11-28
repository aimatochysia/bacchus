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
    private var pendingOpen: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val runtime = BacchusRuntime.get(applicationContext)
        val channel = BrowserChannel(flutterEngine.dartExecutor.binaryMessenger, runtime)
        browser = channel
        flutterEngine.platformViewsController.registry.registerViewFactory(
            GeckoViewFactory.VIEW_TYPE,
            GeckoViewFactory(channel),
        )
        // Keys and paths for the Rust core's encrypted store.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "bacchus/keys")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "storeKey" -> try {
                        val k = DeviceKeys.storeKey(applicationContext)
                        result.success(k.joinToString("") { "%02x".format(it) })
                        k.fill(0)
                    } catch (e: Exception) {
                        result.error("keystore", e.message, null)
                    }
                    "forgetStoreKey" -> { DeviceKeys.forgetStoreKey(applicationContext); result.success(null) }
                    "filesDir" -> result.success(applicationContext.filesDir.absolutePath)
                    else -> result.notImplemented()
                }
            }
        // Saving and opening text files (self-test report, bookmark export and
        // import) through the system file picker, so the user chooses the
        // file. No storage permission.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "bacchus/files")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveText" -> {
                        val name = call.argument<String>("name") ?: "bacchus.txt"
                        val text = call.argument<String>("text") ?: ""
                        val mime = call.argument<String>("mime") ?: "text/plain"
                        pendingSave?.second?.error("superseded", "another save started", null)
                        pendingSave = text to result
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE)
                            .setType(mime)
                            .putExtra(Intent.EXTRA_TITLE, name)
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, REQUEST_SAVE)
                    }
                    "openText" -> {
                        pendingOpen?.error("superseded", "another open started", null)
                        pendingOpen = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE)
                            .setType(call.argument<String>("mime") ?: "*/*")
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, REQUEST_OPEN)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    @Deprecated("Activity result API is not available on FlutterActivity")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        val uri = data?.data?.takeIf { resultCode == Activity.RESULT_OK }
        when (requestCode) {
            REQUEST_SAVE -> {
                val (text, result) = pendingSave ?: return
                pendingSave = null
                if (uri == null) return result.success(false)
                try {
                    contentResolver.openOutputStream(uri, "wt")?.use { it.write(text.toByteArray()) }
                    result.success(true)
                } catch (e: Exception) {
                    result.error("write_failed", e.message, null)
                }
            }
            REQUEST_OPEN -> {
                val result = pendingOpen ?: return
                pendingOpen = null
                if (uri == null) return result.success(null)
                try {
                    val bytes = contentResolver.openInputStream(uri)?.use { input ->
                        val buf = java.io.ByteArrayOutputStream()
                        val chunk = ByteArray(64 * 1024)
                        while (true) {
                            val n = input.read(chunk)
                            if (n < 0) break
                            buf.write(chunk, 0, n)
                            if (buf.size() > MAX_OPEN_BYTES) throw IllegalStateException("file too large")
                        }
                        buf.toByteArray()
                    }
                    result.success(bytes?.toString(Charsets.UTF_8))
                } catch (e: Exception) {
                    result.error("read_failed", e.message, null)
                }
            }
        }
    }

    override fun onDestroy() {
        browser?.close()
        browser = null
        super.onDestroy()
    }

    companion object {
        private const val REQUEST_SAVE = 4201
        private const val REQUEST_OPEN = 4202
        private const val MAX_OPEN_BYTES = 20 * 1024 * 1024
    }
}
