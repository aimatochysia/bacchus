// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.print.PrintManager
import android.view.KeyEvent
import org.mozilla.geckoview.GeckoViewPrintDocumentAdapter
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    private var browser: BrowserChannel? = null
    /** What to write once the user picked a place: a String or a File. */
    private var pendingSave: Pair<Any, MethodChannel.Result>? = null
    private var pendingOpen: MethodChannel.Result? = null
    private var pendingImage: Pair<String, MethodChannel.Result>? = null
    /** Burn when leaving: the exit service runs while Bacchus is in front. */
    private var burnOnExit = false

    /**
     * Keyboard shortcuts (physical or Bluetooth keyboard). Checked here, before
     * the page or a text field sees the key, so they work while a page has
     * focus too. Everything else (Ctrl+C, Ctrl+V, ...) passes through.
     */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val action = shortcutFor(event)
        if (action != null) {
            if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) browser?.shortcut(action)
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    private fun shortcutFor(e: KeyEvent): String? {
        val ctrl = e.isCtrlPressed && !e.isAltPressed && !e.isMetaPressed
        val shift = e.isShiftPressed
        if (e.keyCode == KeyEvent.KEYCODE_F5 && !e.isCtrlPressed && !e.isAltPressed) return "reload"
        if (e.isAltPressed && !e.isCtrlPressed && !shift) {
            return when (e.keyCode) {
                KeyEvent.KEYCODE_DPAD_LEFT -> "back"
                KeyEvent.KEYCODE_DPAD_RIGHT -> "forward"
                else -> null
            }
        }
        if (!ctrl) return null
        return when (e.keyCode) {
            KeyEvent.KEYCODE_T -> if (shift) "reopenTab" else "newTab"
            KeyEvent.KEYCODE_N -> if (shift) "newPrivateTab" else null
            KeyEvent.KEYCODE_W -> if (shift) null else "closeTab"
            KeyEvent.KEYCODE_TAB -> if (shift) "prevTab" else "nextTab"
            KeyEvent.KEYCODE_R -> if (shift) null else "reload"
            KeyEvent.KEYCODE_F -> if (shift) null else "find"
            KeyEvent.KEYCODE_L -> if (shift) null else "address"
            KeyEvent.KEYCODE_H -> if (shift) null else "history"
            KeyEvent.KEYCODE_J -> if (shift) null else "downloads"
            KeyEvent.KEYCODE_B -> if (shift) null else "bookmarks"
            KeyEvent.KEYCODE_D -> if (shift) null else "bookmark"
            in KeyEvent.KEYCODE_1..KeyEvent.KEYCODE_8 -> if (shift) null else "tab${e.keyCode - KeyEvent.KEYCODE_0}"
            KeyEvent.KEYCODE_9 -> if (shift) null else "tabLast"
            // Page zoom: Ctrl+plus (also Ctrl+= and Ctrl+Shift+=), Ctrl+minus, Ctrl+0.
            KeyEvent.KEYCODE_EQUALS, KeyEvent.KEYCODE_PLUS, KeyEvent.KEYCODE_NUMPAD_ADD -> "zoomIn"
            KeyEvent.KEYCODE_MINUS, KeyEvent.KEYCODE_NUMPAD_SUBTRACT -> if (shift) null else "zoomOut"
            KeyEvent.KEYCODE_0, KeyEvent.KEYCODE_NUMPAD_0 -> if (shift) null else "zoomReset"
            else -> null
        }
    }

    override fun onResume() {
        super.onResume()
        if (burnOnExit) ExitService.set(applicationContext, true)
    }

    // The floating mixer button over other apps shows only while Bacchus
    // itself is not on screen.
    override fun onStart() {
        super.onStart()
        MediaHub.setAppVisible(applicationContext, true)
    }

    override fun onStop() {
        MediaHub.setAppVisible(applicationContext, false)
        super.onStop()
    }

    /** The media notification or the floating button opened Bacchus. */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        when (val open = intent.getStringExtra(MediaService.EXTRA_OPEN)) {
            null -> {}
            "mixer" -> browser?.shortcut("mixer")
            else -> open.removePrefix("tab:").toIntOrNull()?.let { browser?.showTab(it) }
        }
    }

    private var pendingNotify: MethodChannel.Result? = null

    @Deprecated("Activity result API is not used here")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        @Suppress("DEPRECATION")
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_NOTIFY) return
        pendingNotify?.success(grantResults.firstOrNull() == android.content.pm.PackageManager.PERMISSION_GRANTED)
        pendingNotify = null
    }

    /** The engine [browser] was made for. */
    private var configured: FlutterEngine? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Seen on first start: called twice for the same engine. A second
        // BrowserChannel would install the built-in extensions again and race
        // the first for their ports, leaving Shields and dark mode deaf.
        android.util.Log.i("bacchus-app", "configureFlutterEngine ${System.identityHashCode(flutterEngine)}, again ${configured === flutterEngine}")
        if (configured === flutterEngine) return
        configured = flutterEngine
        val runtime = BacchusRuntime.get(applicationContext)
        val channel = BrowserChannel(flutterEngine.dartExecutor.binaryMessenger, runtime, applicationContext)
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
        // Fingerprint unlock and screen protection.
        val auth = Auth(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "bacchus/auth")
            .setMethodCallHandler { call, result -> auth.handle(call, result) }
        // App-level settings that only take effect when the engine starts.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "bacchus/app")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setRfpExemptions" -> {
                        BacchusRuntime.setRfpExemptions(applicationContext, call.argument<List<String>>("hosts") ?: emptyList())
                        result.success(null)
                    }
                    "rfpExemptions" -> result.success(BacchusRuntime.rfpExemptions(applicationContext))
                    "setBurnOnExit" -> {
                        burnOnExit = call.argument<Boolean>("on") == true
                        ExitService.set(applicationContext, burnOnExit)
                        result.success(null)
                    }
                    // Only honoured by dev builds (Dart side): the emulator
                    // smoke test starts the app with --ez bacchus_selftest true.
                    "launchOptions" -> result.success(
                        mapOf(
                            "selftest" to (intent?.getBooleanExtra("bacchus_selftest", false) == true),
                            "tabsCheck" to (intent?.getBooleanExtra("bacchus_tabs_check", false) == true),
                        ),
                    )
                    // Print through Android's print screen (which can also
                    // save a PDF), or save the page as a PDF file.
                    "printPage" -> {
                        val b = browser ?: return@setMethodCallHandler result.error("no_browser", null, null)
                        b.pagePdf(call.argument<Int>("tab")) { stream, err ->
                            runOnUiThread {
                                if (stream == null) {
                                    result.error("pdf", err, null)
                                } else {
                                    val pm = getSystemService(Context.PRINT_SERVICE) as PrintManager
                                    pm.print(call.argument<String>("name") ?: "Bacchus page", GeckoViewPrintDocumentAdapter(stream, this), null)
                                    result.success(null)
                                }
                            }
                        }
                    }
                    "savePagePdf" -> {
                        val b = browser ?: return@setMethodCallHandler result.error("no_browser", null, null)
                        val name = (call.argument<String>("name") ?: "page").replace(Regex("[^A-Za-z0-9._ -]"), "_").take(80).ifBlank { "page" }
                        b.pagePdf(call.argument<Int>("tab")) { stream, err ->
                            if (stream == null) {
                                runOnUiThread { result.error("pdf", err, null) }
                                return@pagePdf
                            }
                            Thread {
                                try {
                                    // A temporary copy, deleted once saved (or cancelled).
                                    val dir = java.io.File(cacheDir, PAGE_PDF_DIR).apply { mkdirs() }
                                    val file = java.io.File(dir, "page-${System.currentTimeMillis()}.pdf")
                                    stream.use { input -> file.outputStream().use { input.copyTo(it) } }
                                    runOnUiThread {
                                        pendingSave?.second?.error("superseded", "another save started", null)
                                        pendingSave = file to result
                                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
                                            .addCategory(Intent.CATEGORY_OPENABLE)
                                            .setType("application/pdf")
                                            .putExtra(Intent.EXTRA_TITLE, "$name.pdf")
                                        @Suppress("DEPRECATION")
                                        startActivityForResult(intent, REQUEST_SAVE)
                                    }
                                } catch (e: Exception) {
                                    runOnUiThread { result.error("pdf", e.message, null) }
                                }
                            }.start()
                        }
                    }
                    // The media notification needs this on Android 13+;
                    // asked the first time a page plays sound.
                    "askNotifications" -> {
                        if (android.os.Build.VERSION.SDK_INT < 33 ||
                            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) == android.content.pm.PackageManager.PERMISSION_GRANTED
                        ) {
                            result.success(true)
                        } else {
                            pendingNotify?.success(false)
                            pendingNotify = result
                            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFY)
                        }
                    }
                    "notificationsAllowed" -> result.success(
                        android.os.Build.VERSION.SDK_INT < 33 ||
                            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) == android.content.pm.PackageManager.PERMISSION_GRANTED,
                    )
                    "restart" -> {
                        result.success(null)
                        val intent = packageManager.getLaunchIntentForPackage(packageName)
                            ?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
                        startActivity(intent)
                        finishAffinity()
                        Runtime.getRuntime().exit(0)
                    }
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
                    "saveFile" -> {
                        // Only files in our own download cache can be saved this way.
                        val path = call.argument<String>("path") ?: ""
                        val file = java.io.File(path).canonicalFile
                        val cache = java.io.File(cacheDir, "downloads").canonicalFile
                        if (file.parentFile != cache || !file.isFile) {
                            return@setMethodCallHandler result.error("bad_path", "not a download", null)
                        }
                        pendingSave?.second?.error("superseded", "another save started", null)
                        pendingSave = file to result
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE)
                            .setType(call.argument<String>("mime")?.ifBlank { null } ?: "application/octet-stream")
                            .putExtra(Intent.EXTRA_TITLE, call.argument<String>("name") ?: "download")
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, REQUEST_SAVE)
                    }
                    // New tab page picture: the system photo picker (no
                    // storage permission), copied scaled down into app storage.
                    "pickBackground" -> {
                        val slot = backgroundSlot(call.argument<String>("slot"))
                            ?: return@setMethodCallHandler result.error("bad_slot", null, null)
                        pendingImage?.second?.success(null)
                        pendingImage = slot to result
                        val intent = if (android.os.Build.VERSION.SDK_INT >= 33) {
                            Intent(android.provider.MediaStore.ACTION_PICK_IMAGES).setType("image/*")
                        } else {
                            Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("image/*")
                        }
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, REQUEST_IMAGE)
                    }
                    "backgroundPath" -> {
                        val slot = backgroundSlot(call.argument<String>("slot"))
                        val f = slot?.let { backgroundFile(it) }
                        result.success(f?.takeIf { it.isFile }?.absolutePath)
                    }
                    "removeBackground" -> {
                        val slot = backgroundSlot(call.argument<String>("slot"))
                        result.success(slot?.let { backgroundFile(it).delete() } ?: false)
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

    @Deprecated("Activity result API is not used here")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        val uri = data?.data?.takeIf { resultCode == Activity.RESULT_OK }
        when (requestCode) {
            REQUEST_SAVE -> {
                val (source, result) = pendingSave ?: return
                pendingSave = null
                val temp = (source as? java.io.File)?.takeIf { it.parentFile?.name == PAGE_PDF_DIR }
                if (uri == null) {
                    temp?.delete()
                    return result.success(false)
                }
                try {
                    contentResolver.openOutputStream(uri, "wt")?.use { out ->
                        when (source) {
                            is String -> out.write(source.toByteArray())
                            is java.io.File -> source.inputStream().use { it.copyTo(out, 64 * 1024) }
                        }
                    }
                    result.success(true)
                } catch (e: Exception) {
                    result.error("write_failed", e.message, null)
                } finally {
                    temp?.delete()
                }
            }
            REQUEST_IMAGE -> {
                val (slot, result) = pendingImage ?: return
                pendingImage = null
                if (uri == null) return result.success(null)
                Thread {
                    val path = try {
                        saveBackground(uri, backgroundFile(slot))
                    } catch (e: Exception) {
                        null
                    }
                    runOnUiThread {
                        if (path == null) result.error("image", "could not read the picture", null) else result.success(path)
                    }
                }.start()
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

    private fun backgroundSlot(v: String?): String? = v?.takeIf { it == "normal" || it == "private" }

    private fun backgroundFile(slot: String): java.io.File =
        java.io.File(java.io.File(filesDir, "backgrounds").apply { mkdirs() }, "$slot.jpg")

    /** Decodes the picked picture at most [MAX_BACKGROUND] px on its long
     *  side (turned upright on Android 9+) and saves it as a JPEG. */
    private fun saveBackground(uri: android.net.Uri, dest: java.io.File): String? {
        val bmp: android.graphics.Bitmap = if (android.os.Build.VERSION.SDK_INT >= 28) {
            val src = android.graphics.ImageDecoder.createSource(contentResolver, uri)
            android.graphics.ImageDecoder.decodeBitmap(src) { decoder, info, _ ->
                val w = info.size.width
                val h = info.size.height
                val long = maxOf(w, h)
                if (long > MAX_BACKGROUND) {
                    val f = MAX_BACKGROUND.toFloat() / long
                    decoder.setTargetSize((w * f).toInt().coerceAtLeast(1), (h * f).toInt().coerceAtLeast(1))
                }
                decoder.allocator = android.graphics.ImageDecoder.ALLOCATOR_SOFTWARE
            }
        } else {
            val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
            contentResolver.openInputStream(uri)?.use { android.graphics.BitmapFactory.decodeStream(it, null, bounds) }
            var sample = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= MAX_BACKGROUND) sample *= 2
            val opts = android.graphics.BitmapFactory.Options().apply { inSampleSize = sample }
            contentResolver.openInputStream(uri)?.use { android.graphics.BitmapFactory.decodeStream(it, null, opts) }
                ?: return null
        }
        val tmp = java.io.File(dest.parentFile, dest.name + ".tmp")
        try {
            tmp.outputStream().use { bmp.compress(android.graphics.Bitmap.CompressFormat.JPEG, 88, it) }
        } finally {
            bmp.recycle()
        }
        if (!tmp.renameTo(dest)) {
            tmp.delete()
            return null
        }
        return dest.absolutePath
    }

    override fun onDestroy() {
        browser?.close()
        browser = null
        configured = null
        super.onDestroy()
    }

    companion object {
        private const val REQUEST_SAVE = 4201
        private const val REQUEST_OPEN = 4202
        private const val REQUEST_NOTIFY = 4203
        private const val REQUEST_IMAGE = 4204
        private const val MAX_BACKGROUND = 2560
        private const val MAX_OPEN_BYTES = 20 * 1024 * 1024
        private const val PAGE_PDF_DIR = "pagepdf"
    }
}
