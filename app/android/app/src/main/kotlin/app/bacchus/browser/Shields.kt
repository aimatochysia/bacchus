// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import org.mozilla.geckoview.GeckoResult
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.GeckoSession
import org.mozilla.geckoview.WebExtension

/**
 * The built-in Bacchus Shields extension (app/assets/extensions/shields):
 * adblock-rust in WebAssembly, installed with ensureBuiltIn so users can't
 * add or swap extensions (PLAN.md 3.1). The background script keeps a native
 * port open for status and per-site config; content scripts report each
 * tab's blocked count through the tab's session.
 */
class Shields private constructor(private val runtime: GeckoRuntime) {
    /** Where status goes: the current BrowserChannel (see [get]). */
    var onStatus: (Map<String, Any?>) -> Unit = {}
    private var started = false

    private var extension: WebExtension? = null
    private var port: WebExtension.Port? = null
    private var config: JSONObject = JSONObject().put("type", "config").put("enabled", true)
    private val pendingSessions = mutableListOf<Pair<GeckoSession, (Int) -> Unit>>()
    var error: String? = null
        private set

    /** Installs the extension once per process; later calls do nothing. */
    fun start() {
        if (started) return
        started = true
        runtime.webExtensionController
            .ensureBuiltIn(URI, ID)
            .then { ext ->
                // Private tabs need blocking too.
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
                ext.setMessageDelegate(appDelegate, "bacchus")
                pendingSessions.forEach { (s, cb) -> attachNow(ext, s, cb) }
                pendingSessions.clear()
            }, { e ->
                error = e?.message ?: "install failed"
                Log.w(TAG, "install failed: $error")
                onStatus(mapOf("ready" to false, "errors" to mapOf("install" to error)))
            })
    }

    /** Routes a tab's blocked counts to [onBlocked]. */
    fun attach(session: GeckoSession, onBlocked: (Int) -> Unit) {
        val ext = extension
        if (ext == null) pendingSessions.add(session to onBlocked) else attachNow(ext, session, onBlocked)
    }

    fun detach(session: GeckoSession) {
        pendingSessions.removeAll { it.first === session }
    }

    private fun attachNow(ext: WebExtension, session: GeckoSession, onBlocked: (Int) -> Unit) {
        session.webExtensionController.setMessageDelegate(
            ext,
            object : WebExtension.MessageDelegate {
                override fun onMessage(
                    nativeApp: String,
                    message: Any,
                    sender: WebExtension.MessageSender,
                ): GeckoResult<Any>? {
                    val m = message as? JSONObject ?: return null
                    if (m.optString("type") == "blocked") onBlocked(m.optInt("count"))
                    return GeckoResult.fromValue(null)
                }
            },
            "bacchus",
        )
    }

    /** "shields" (adblock-rust) or "ubo" (bundled uBlock Origin blocks). */
    private var engine = "shields"

    fun configure(enabled: Boolean, shieldsOff: List<String>) {
        config = JSONObject().put("type", "config").put("enabled", enabled)
            .put("shieldsOff", JSONArray(shieldsOff)).put("engine", engine)
        port?.postMessage(config)
    }

    fun setEngine(name: String) {
        engine = name
        config.put("engine", name)
        port?.postMessage(config)
    }

    fun update() {
        port?.postMessage(JSONObject().put("type", "update"))
    }

    fun requestStatus() {
        port?.postMessage(JSONObject().put("type", "status?"))
            ?: onStatus(mapOf("ready" to false, "errors" to mapOf("port" to (error ?: "extension not connected yet"))))
    }

    private val checks = mutableMapOf<Int, (String) -> Unit>()
    private var nextCheck = 1

    /** What Shields would do with this request (for the self-test): JSON. */
    fun check(url: String, source: String, type: String, answer: (String) -> Unit) {
        val p = port ?: return answer("{\"error\":\"not connected\"}")
        val id = nextCheck++
        checks[id] = answer
        p.postMessage(
            JSONObject().put("type", "check").put("id", id).put("url", url)
                .put("source", source).put("requestType", type),
        )
    }

    private val portDelegate = object : WebExtension.PortDelegate {
        override fun onPortMessage(message: Any, port: WebExtension.Port) {
            val m = message as? JSONObject ?: return
            if (m.optString("type") == "check") {
                checks.remove(m.optInt("id"))?.invoke(m.toString())
                return
            }
            if (m.optString("type") == "status") {
                @Suppress("UNCHECKED_CAST")
                onStatus(toKotlin(m) as Map<String, Any?>)
            }
        }

        override fun onDisconnect(port: WebExtension.Port) {
            Log.i(TAG, "port disconnected (current ${this@Shields.port === port})")
            if (this@Shields.port === port) this@Shields.port = null
        }
    }

    private val appDelegate = object : WebExtension.MessageDelegate {
        override fun onConnect(port: WebExtension.Port) {
            Log.i(TAG, "port connected")
            this@Shields.port = port
            port.setDelegate(portDelegate)
            port.postMessage(config)
        }
    }

    companion object {
        private var instance: Shields? = null

        /**
         * One per process. The extension's background keeps its port to the
         * object that first answered it, so a second BrowserChannel (the
         * activity made again in the same process) must reuse this one, or
         * it would never hear from the extension.
         */
        fun get(runtime: GeckoRuntime): Shields = instance ?: Shields(runtime).also { instance = it }

        const val ID = "shields@bacchus.app"
        private const val TAG = "bacchus-shields"
        const val URI = "resource://android/assets/flutter_assets/assets/extensions/shields/"

        /** JSON from the extension → values the Flutter codec can send. */
        fun toKotlin(v: Any?): Any? = when (v) {
            is JSONObject -> v.keys().asSequence().associateWith { toKotlin(v.opt(it)) }
            is JSONArray -> (0 until v.length()).map { toKotlin(v.opt(it)) }
            JSONObject.NULL -> null
            else -> v
        }
    }
}
