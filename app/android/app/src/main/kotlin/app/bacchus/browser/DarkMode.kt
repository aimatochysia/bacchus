// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import android.util.Log
import org.json.JSONObject
import org.mozilla.geckoview.GeckoResult
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.GeckoSession
import org.mozilla.geckoview.WebExtension

/**
 * The built-in dark mode extension (app/assets/extensions/dark, Dark Reader
 * inside). Flutter sends the config; it is kept here and re-sent whenever
 * the extension's background page connects.
 */
class DarkMode private constructor(private val runtime: GeckoRuntime) {
    /** Where status goes: the current BrowserChannel (see [get]). */
    var onStatus: (Map<String, Any?>) -> Unit = {}
    private var started = false
    private var extension: WebExtension? = null
    private val pendingSessions = mutableListOf<Pair<GeckoSession, Map<String, WebExtension.MessageDelegate>>>()

    /**
     * Messages from this extension's content scripts in [session] go to
     * [delegates], by native app name ("bacchus": tab volume in media.js,
     * "bacchus_reader": reader view in reader.js), so the app knows which
     * tab sent them.
     */
    fun attach(session: GeckoSession, delegates: Map<String, WebExtension.MessageDelegate>) {
        val ext = extension
        if (ext == null) {
            pendingSessions.add(session to delegates)
        } else {
            attachNow(ext, session, delegates)
        }
    }

    private fun attachNow(ext: WebExtension, session: GeckoSession, delegates: Map<String, WebExtension.MessageDelegate>) {
        delegates.forEach { (app, d) -> session.webExtensionController.setMessageDelegate(ext, d, app) }
    }

    fun detach(session: GeckoSession) {
        pendingSessions.removeAll { it.first === session }
    }

    private var port: WebExtension.Port? = null

    /** True while the extension's background page is connected to the app. */
    val connected: Boolean get() = port != null
    private var config: JSONObject = JSONObject().put("type", "config").put("enabled", false)
    var error: String? = null
        private set

    /** Installs the extension once per process; later calls do nothing. */
    fun start() {
        if (started) return
        started = true
        runtime.webExtensionController
            .ensureBuiltIn(URI, ID)
            .then { ext ->
                if (ext == null || ext.metaData.allowedInPrivateBrowsing) {
                    GeckoResult.fromValue(ext)
                } else {
                    runtime.webExtensionController.setAllowedInPrivateBrowsing(ext, true)
                }
            }
            .accept({ ext ->
                Log.i(TAG, "installed ${ext?.metaData?.version}, private ${ext?.metaData?.allowedInPrivateBrowsing}")
                if (ext == null) return@accept
                extension = ext
                ext.setMessageDelegate(delegate, "bacchus")
                pendingSessions.forEach { (s, d) -> attachNow(ext, s, d) }
                pendingSessions.clear()
            }, { e ->
                error = e?.message
                Log.w(TAG, "install failed: $error")
            })
    }

    /** [json] is the config map from Flutter (enabled, brightness, ..., sites). */
    fun configure(json: Map<String, Any?>) {
        config = JSONObject(json).put("type", "config")
        port?.postMessage(config)
    }

    /** Asks the extension what each page did; answered through [onStatus]. */
    fun requestStatus() {
        port?.postMessage(JSONObject().put("type", "status?"))
            ?: onStatus(mapOf("connected" to false, "error" to (error ?: "extension not connected")))
    }

    private val delegate = object : WebExtension.MessageDelegate {
        override fun onConnect(p: WebExtension.Port) {
            Log.i(TAG, "port connected")
            port = p
            p.setDelegate(object : WebExtension.PortDelegate {
                override fun onPortMessage(message: Any, port: WebExtension.Port) {
                    val m = message as? JSONObject ?: return
                    when (m.optString("type")) {
                        "ready" -> port.postMessage(config)
                        "status" -> {
                            @Suppress("UNCHECKED_CAST")
                            val status = Shields.toKotlin(m) as Map<String, Any?>
                            onStatus(status + ("connected" to true))
                        }
                    }
                }

                override fun onDisconnect(port: WebExtension.Port) {
                    Log.i(TAG, "port disconnected (current ${this@DarkMode.port === port})")
                    if (this@DarkMode.port === port) this@DarkMode.port = null
                }
            })
            p.postMessage(config)
        }
    }

    companion object {
        private var instance: DarkMode? = null

        /**
         * One per process. The extension's background keeps its port to the
         * object that first answered it, so a second BrowserChannel (the
         * activity made again in the same process) must reuse this one, or
         * it would never hear from the extension.
         */
        fun get(runtime: GeckoRuntime): DarkMode = instance ?: DarkMode(runtime).also { instance = it }

        const val ID = "dark@bacchus.app"
        private const val TAG = "bacchus-dark"
        const val URI = "resource://android/assets/flutter_assets/assets/extensions/dark/"
    }
}
