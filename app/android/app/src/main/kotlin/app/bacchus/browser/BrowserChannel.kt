// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import org.mozilla.geckoview.AllowOrDeny
import org.mozilla.geckoview.GeckoResult
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.GeckoSession
import org.mozilla.geckoview.GeckoSession.PromptDelegate.AlertPrompt
import org.mozilla.geckoview.GeckoSession.PromptDelegate.PopupPrompt
import org.mozilla.geckoview.GeckoSession.PromptDelegate.PromptResponse
import org.mozilla.geckoview.GeckoSessionSettings
import org.mozilla.geckoview.GeckoView

/**
 * Tabs and the `bacchus/browser` method channel.
 *
 * Each tab is a GeckoSession. Private tabs use private mode plus their own
 * `contextId`, so two private tabs never share cookies or storage
 * (PLAN.md 3.6). Only the selected tab is attached to the on-screen GeckoView.
 *
 * Flutter → Kotlin: newTab, closeTab, selectTab, load, back, forward, reload,
 * stop, deviceInfo. Kotlin → Flutter (all with a `tab` id): onPageStart,
 * onPageStop, onProgress, onCanGoBack, onCanGoForward, onTitle,
 * onPopupBlocked, onSelfTestReport, onAlert.
 *
 * Every popup and new-window request is denied here and reported to Flutter,
 * which shows the Trust / Allow once / Deny / Block chip (PLAN.md 3.2).
 */
class BrowserChannel(messenger: BinaryMessenger, private val runtime: GeckoRuntime) :
    MethodChannel.MethodCallHandler {

    private class Tab(val id: Int, val private: Boolean, val session: GeckoSession) {
        var url: String? = null
    }

    private val channel = MethodChannel(messenger, "bacchus/browser")
    private val tabs = LinkedHashMap<Int, Tab>()
    private var nextId = 1
    private var selected: Int? = null
    private var view: GeckoView? = null

    init {
        channel.setMethodCallHandler(this)
    }

    private fun newTab(private: Boolean): Tab {
        val settings = GeckoSessionSettings.Builder()
            .usePrivateMode(private)
            .useTrackingProtection(true)
        if (private) settings.contextId("private-" + UUID.randomUUID())
        val session = GeckoSession(settings.build())
        val tab = Tab(nextId++, private, session)
        wire(tab)
        session.open(runtime)
        tabs[tab.id] = tab
        return tab
    }

    private fun wire(tab: Tab) {
        val s = tab.session
        s.progressDelegate = object : GeckoSession.ProgressDelegate {
            override fun onPageStart(session: GeckoSession, url: String) {
                tab.url = url
                emit(tab, "onPageStart", url)
            }

            override fun onPageStop(session: GeckoSession, success: Boolean) =
                emit(tab, "onPageStop", success)

            override fun onProgressChange(session: GeckoSession, progress: Int) =
                emit(tab, "onProgress", progress)
        }
        s.navigationDelegate = object : GeckoSession.NavigationDelegate {
            override fun onCanGoBack(session: GeckoSession, canGoBack: Boolean) =
                emit(tab, "onCanGoBack", canGoBack)

            override fun onCanGoForward(session: GeckoSession, canGoForward: Boolean) =
                emit(tab, "onCanGoForward", canGoForward)

            // window.open / target=_blank, including ones from a click.
            override fun onNewSession(session: GeckoSession, uri: String): GeckoResult<GeckoSession>? {
                reportPopup(tab, uri)
                return null
            }
        }
        s.contentDelegate = object : GeckoSession.ContentDelegate {
            override fun onTitleChange(session: GeckoSession, title: String?) =
                emit(tab, "onTitle", title ?: "")
        }
        s.promptDelegate = object : GeckoSession.PromptDelegate {
            // Popups opened without a user gesture.
            override fun onPopupPrompt(session: GeckoSession, prompt: PopupPrompt): GeckoResult<PromptResponse> {
                reportPopup(tab, prompt.targetUri ?: "")
                return GeckoResult.fromValue(prompt.confirm(AllowOrDeny.DENY))
            }

            // The dev self-test page reports through alert(); only accepted
            // from the bundled data: page, everything else is just dismissed.
            override fun onAlertPrompt(session: GeckoSession, prompt: AlertPrompt): GeckoResult<PromptResponse> {
                val msg = prompt.message ?: ""
                if (msg.startsWith(SELFTEST_PREFIX) && tab.url?.startsWith("data:") == true) {
                    emit(tab, "onSelfTestReport", msg.removePrefix(SELFTEST_PREFIX))
                } else {
                    emit(tab, "onAlert", msg)
                }
                return GeckoResult.fromValue(prompt.dismiss())
            }
        }
    }

    private fun reportPopup(tab: Tab, target: String) {
        emit(tab, "onPopupBlocked", mapOf("opener" to (tab.url ?: ""), "target" to target))
    }

    private fun select(id: Int) {
        val tab = tabs[id] ?: return
        selected = id
        view?.let { v ->
            if (v.session !== tab.session) {
                v.releaseSession()
                v.setSession(tab.session)
            }
        }
    }

    fun attach(v: GeckoView) {
        view = v
        selected?.let { tabs[it] }?.let { v.setSession(it.session) }
    }

    fun detach(v: GeckoView) {
        v.releaseSession()
        if (view === v) view = null
    }

    fun close() {
        channel.setMethodCallHandler(null)
        view?.releaseSession()
        tabs.values.forEach { it.session.close() }
        tabs.clear()
    }

    private fun emit(tab: Tab, method: String, arg: Any?) {
        channel.invokeMethod(method, mapOf("tab" to tab.id, "value" to arg))
    }

    private fun target(call: MethodCall): Tab? =
        (call.argument<Int>("tab") ?: selected)?.let { tabs[it] }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "newTab" -> {
                val tab = newTab(call.argument<Boolean>("private") == true)
                if (call.argument<Boolean>("select") != false) select(tab.id)
                call.argument<String>("url")?.takeIf { it.isNotBlank() }?.let { tab.session.loadUri(it) }
                result.success(tab.id)
            }
            "closeTab" -> {
                val id = call.argument<Int>("tab")
                val tab = id?.let { tabs.remove(it) }
                if (tab != null) {
                    if (view?.session === tab.session) view?.releaseSession()
                    tab.session.close()
                    if (selected == id) selected = null
                }
                result.success(tab != null)
            }
            "selectTab" -> {
                val id = call.argument<Int>("tab")
                if (id == null || !tabs.containsKey(id)) {
                    result.error("no_tab", "unknown tab $id", null)
                } else {
                    select(id)
                    result.success(null)
                }
            }
            "load" -> {
                val url = call.argument<String>("url")
                val tab = target(call)
                when {
                    url.isNullOrBlank() -> result.error("bad_args", "url required", null)
                    tab == null -> result.error("no_tab", "no tab", null)
                    else -> { tab.session.loadUri(url); result.success(null) }
                }
            }
            "back" -> { target(call)?.session?.goBack(); result.success(null) }
            "forward" -> { target(call)?.session?.goForward(); result.success(null) }
            "reload" -> { target(call)?.session?.reload(); result.success(null) }
            "stop" -> { target(call)?.session?.stop(); result.success(null) }
            "deviceInfo" -> result.success(
                mapOf(
                    "android" to Build.VERSION.RELEASE,
                    "sdk" to Build.VERSION.SDK_INT,
                    "device" to "${Build.MANUFACTURER} ${Build.MODEL}",
                    "abi" to (Build.SUPPORTED_ABIS.firstOrNull() ?: ""),
                    "gecko" to org.mozilla.geckoview.BuildConfig.MOZ_APP_VERSION,
                    "app" to BuildConfig.VERSION_NAME,
                ),
            )
            else -> result.notImplemented()
        }
    }

    companion object {
        const val SELFTEST_PREFIX = "BACCHUS_SELFTEST:"
    }
}
