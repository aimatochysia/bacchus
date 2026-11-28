// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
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
 * M0 browser bridge: one tab, driven from Flutter over the `bacchus/browser`
 * method channel. Flutter → Kotlin: load, back, forward, reload, stop,
 * openPopup. Kotlin → Flutter: onPageStart, onPageStop, onProgress,
 * onCanGoBack, onCanGoForward, onTitle, onPopupBlocked.
 *
 * Every popup and new-window request is denied here and reported to Flutter,
 * which shows the Trust / Allow once / Deny / Block chip (PLAN.md 3.2).
 */
class BrowserChannel(messenger: BinaryMessenger, private val runtime: GeckoRuntime) :
    MethodChannel.MethodCallHandler {

    private val channel = MethodChannel(messenger, "bacchus/browser")
    private val session = GeckoSession(
        GeckoSessionSettings.Builder()
            .usePrivateMode(false)
            .useTrackingProtection(true)
            .build(),
    )
    private var currentUrl: String? = null

    init {
        channel.setMethodCallHandler(this)
        session.progressDelegate = object : GeckoSession.ProgressDelegate {
            override fun onPageStart(session: GeckoSession, url: String) {
                currentUrl = url
                emit("onPageStart", url)
            }

            override fun onPageStop(session: GeckoSession, success: Boolean) =
                emit("onPageStop", success)

            override fun onProgressChange(session: GeckoSession, progress: Int) =
                emit("onProgress", progress)
        }
        session.navigationDelegate = object : GeckoSession.NavigationDelegate {
            override fun onCanGoBack(session: GeckoSession, canGoBack: Boolean) =
                emit("onCanGoBack", canGoBack)

            override fun onCanGoForward(session: GeckoSession, canGoForward: Boolean) =
                emit("onCanGoForward", canGoForward)

            // window.open / target=_blank, including ones from a click.
            override fun onNewSession(session: GeckoSession, uri: String): GeckoResult<GeckoSession>? {
                reportPopup(uri)
                return null
            }
        }
        session.contentDelegate = object : GeckoSession.ContentDelegate {
            override fun onTitleChange(session: GeckoSession, title: String?) =
                emit("onTitle", title ?: "")
        }
        session.promptDelegate = object : GeckoSession.PromptDelegate {
            // Popups opened without a user gesture.
            override fun onPopupPrompt(session: GeckoSession, prompt: PopupPrompt): GeckoResult<PromptResponse> {
                reportPopup(prompt.targetUri ?: "")
                return GeckoResult.fromValue(prompt.confirm(AllowOrDeny.DENY))
            }

            // The dev self-test page reports through alert(); only accepted
            // from the bundled data: page, everything else is just dismissed.
            override fun onAlertPrompt(session: GeckoSession, prompt: AlertPrompt): GeckoResult<PromptResponse> {
                val msg = prompt.message ?: ""
                if (msg.startsWith(SELFTEST_PREFIX) && currentUrl?.startsWith("data:") == true) {
                    emit("onSelfTestReport", msg.removePrefix(SELFTEST_PREFIX))
                } else {
                    emit("onAlert", msg)
                }
                return GeckoResult.fromValue(prompt.dismiss())
            }
        }
        session.open(runtime)
    }

    private fun reportPopup(target: String) {
        emit("onPopupBlocked", mapOf("opener" to (currentUrl ?: ""), "target" to target))
    }

    fun attach(view: GeckoView) {
        view.setSession(session)
    }

    fun detach(view: GeckoView) {
        view.releaseSession()
    }

    fun close() {
        channel.setMethodCallHandler(null)
        session.close()
    }

    private fun emit(method: String, arg: Any?) {
        channel.invokeMethod(method, arg)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "load", "openPopup" -> {
                val url = call.argument<String>("url")
                if (url.isNullOrBlank()) {
                    result.error("bad_args", "url required", null)
                    return
                }
                session.loadUri(url)
                result.success(null)
            }
            "back" -> { session.goBack(); result.success(null) }
            "forward" -> { session.goForward(); result.success(null) }
            "reload" -> { session.reload(); result.success(null) }
            "stop" -> { session.stop(); result.success(null) }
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
