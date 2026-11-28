// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import org.json.JSONObject
import org.mozilla.geckoview.GeckoResult
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.WebExtension

/**
 * The built-in dark mode extension (app/assets/extensions/dark, Dark Reader
 * inside). Flutter sends the config; it is kept here and re-sent whenever
 * the extension's background page connects.
 */
class DarkMode(
    private val runtime: GeckoRuntime,
    private val onStatus: (Map<String, Any?>) -> Unit,
) {
    private var port: WebExtension.Port? = null

    /** True while the extension's background page is connected to the app. */
    val connected: Boolean get() = port != null
    private var config: JSONObject = JSONObject().put("type", "config").put("enabled", false)
    var error: String? = null
        private set

    fun start() {
        runtime.webExtensionController
            .ensureBuiltIn(URI, ID)
            .then { ext ->
                if (ext == null || ext.metaData.allowedInPrivateBrowsing) {
                    GeckoResult.fromValue(ext)
                } else {
                    runtime.webExtensionController.setAllowedInPrivateBrowsing(ext, true)
                }
            }
            .accept({ ext -> ext?.setMessageDelegate(delegate, "bacchus") }, { e -> error = e?.message })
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
                    if (this@DarkMode.port === port) this@DarkMode.port = null
                }
            })
            p.postMessage(config)
        }
    }

    companion object {
        const val ID = "dark@bacchus.app"
        const val URI = "resource://android/assets/flutter_assets/assets/extensions/dark/"
    }
}
