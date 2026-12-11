// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import android.os.Build
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import org.mozilla.geckoview.AllowOrDeny
import org.mozilla.geckoview.Autocomplete
import org.mozilla.geckoview.GeckoResult
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.GeckoSession
import org.mozilla.geckoview.GeckoSession.PromptDelegate.AlertPrompt
import org.mozilla.geckoview.GeckoSession.PromptDelegate.PopupPrompt
import org.mozilla.geckoview.GeckoSession.PromptDelegate.PromptResponse
import org.mozilla.geckoview.GeckoSessionSettings
import org.mozilla.geckoview.GeckoView
import org.mozilla.geckoview.GeckoWebExecutor
import org.mozilla.geckoview.MediaSession
import org.mozilla.geckoview.TranslationsController
import org.mozilla.geckoview.WebExtension
import org.json.JSONObject
import android.hardware.input.InputManager
import android.view.InputDevice
import android.view.KeyEvent
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import org.mozilla.geckoview.StorageController
import org.mozilla.geckoview.WebRequest
import org.mozilla.geckoview.WebResponse

/**
 * Tabs and the `bacchus/browser` method channel.
 *
 * Each tab is a GeckoSession. Private tabs use private mode plus their own
 * `contextId`, so two private tabs never share cookies or storage
 * (PLAN.md 3.6). Only the selected tab is attached to the on-screen GeckoView.
 *
 * Flutter → Kotlin: newTab, closeTab, selectTab, load, back, forward, reload,
 * stop, deviceInfo. Kotlin → Flutter (all with a `tab` id): onPageStart,
 * onPageStop, onLocation, onProgress, onCanGoBack, onCanGoForward, onTitle,
 * onPopupBlocked, onSelfTestReport, onAlert.
 *
 * Every popup and new-window request is denied here and reported to Flutter,
 * which shows the Trust / Allow once / Deny / Block chip (PLAN.md 3.2).
 *
 * Every top-level http(s) load is first checked by Flutter (`checkLoad`)
 * against the local phishing/malware lists; a denied load gets a warning page.
 * Downloads go through [Downloads]. `fetch` downloads list updates through
 * Gecko's own network stack (encrypted DNS, no cookies).
 */
class BrowserChannel(
    messenger: BinaryMessenger,
    private val runtime: GeckoRuntime,
    runtimeContext: android.content.Context,
) :
    MethodChannel.MethodCallHandler {

    private class Tab(val id: Int, val private: Boolean, val session: GeckoSession) {
        var url: String? = null
        var input: InputConnection? = null
        /** Caret when a backspace swipe started (-1 = unknown). */
        var sweepCaret = -1

        /** Restored tab not opened yet: its saved state, applied on first use. */
        var pendingState: String? = null

        /** Loads as a desktop site (desktop user agent and viewport). */
        var desktop = false

        // ---- sound (audio mixer) ----
        /** The page's media session, once Gecko made one (it stays per tab). */
        var media: MediaSession? = null
        var mediaActive = false
        var playing = false
        var mediaTitle = ""

        /** When this tab last started playing (the notification follows it). */
        var playedAt = 0L

        /** Mixer volume in percent, and mute; for this tab only, never saved. */
        var volume = 100
        var muted = false

        /** media.js ports of this tab's frames that have media. */
        val mediaPorts = mutableListOf<WebExtension.Port>()

        // ---- reader view (reader.js, top frame) ----
        /** Port of the current page's reader.js, once it found an article. */
        var readerPort: WebExtension.Port? = null
        var readerOn = false
    }

    /** Play/pause/stop from the media notification. */
    private val hubControl: (Int, String) -> Unit = { id, action -> tabs[id]?.let { mediaControl(it, action) } }

    // ---- audio mixer settings (from Flutter) ----
    /** Several tabs may play at once; off: a tab that starts pauses the rest. */
    private var mediaMultiple = false

    /** Keep playing in the background, with the media notification. */
    private var mediaBackground = true

    private fun mediaState(tab: Tab): Map<String, Any?> = mapOf(
        "active" to tab.mediaActive,
        "playing" to tab.playing,
        "title" to tab.mediaTitle,
        "volume" to tab.volume,
        "muted" to tab.muted,
    )

    private fun mediaChanged(tab: Tab) {
        emit(tab, "onMedia", mediaState(tab))
        refreshNotification()
    }

    /** The media notification follows the tab that played last. */
    private fun refreshNotification() {
        val pick = if (!mediaBackground) {
            null
        } else {
            tabs.values.filter { it.mediaActive && it.playing }.maxByOrNull { it.playedAt }
                ?: tabs.values.filter { it.mediaActive }.maxByOrNull { it.playedAt }
        }
        MediaHub.update(
            appContext,
            pick?.let {
                val site = it.url?.let { u -> android.net.Uri.parse(u).host?.removePrefix("www.") } ?: ""
                MediaHub.Now(it.id, it.private, it.mediaTitle, site, it.playing)
            },
        )
    }

    private fun mediaControl(tab: Tab, action: String) {
        val m = tab.media ?: return
        when (action) {
            "play" -> m.play()
            "pause" -> m.pause()
            "stop" -> m.stop()
        }
    }

    /** The share media.js plays at: the mixer volume, or 0 when muted (so
     *  mute works even before Gecko made a media session for the tab). */
    private fun volumeMessage(tab: Tab) =
        JSONObject().put("type", "volume").put("volume", if (tab.muted) 0.0 else tab.volume / 100.0)

    private fun sendVolume(tab: Tab) {
        val msg = volumeMessage(tab)
        tab.mediaPorts.toList().forEach { p ->
            try {
                p.postMessage(msg)
            } catch (e: Exception) {
                tab.mediaPorts.remove(p)
            }
        }
    }

    /** Ports from media.js in [tab]'s frames (see DarkMode.attach). */
    private fun mediaDelegate(tab: Tab) = object : WebExtension.MessageDelegate {
        override fun onConnect(port: WebExtension.Port) {
            tab.mediaPorts.add(port)
            port.setDelegate(object : WebExtension.PortDelegate {
                override fun onPortMessage(message: Any, port: WebExtension.Port) {
                    val m = message as? JSONObject ?: return
                    if (m.optString("type") == "media") emit(tab, "onMediaReport", Shields.toKotlin(m))
                }

                override fun onDisconnect(port: WebExtension.Port) {
                    tab.mediaPorts.remove(port)
                }
            })
            if (tab.volume != 100 || tab.muted) {
                try { port.postMessage(volumeMessage(tab)) } catch (_: Exception) {}
            }
        }
    }

    /** Reader view: reader.js says the page is an article, and how showing it went. */
    private fun readerDelegate(tab: Tab) = object : WebExtension.MessageDelegate {
        override fun onConnect(port: WebExtension.Port) {
            tab.readerPort?.let { old -> if (old !== port) try { old.disconnect() } catch (_: Exception) {} }
            tab.readerPort = port
            Log.i("BacchusReader", "port open for tab ${tab.id}")
            port.setDelegate(object : WebExtension.PortDelegate {
                override fun onPortMessage(message: Any, port: WebExtension.Port) {
                    val m = message as? JSONObject ?: return
                    if (tab.readerPort !== port) return
                    Log.i("BacchusReader", "tab ${tab.id}: ${m.optString("type")}")
                    when (m.optString("type")) {
                        "readerable" -> emit(tab, "onReader", mapOf("readerable" to true, "on" to tab.readerOn, "url" to m.optString("url")))
                        "state" -> {
                            tab.readerOn = m.optBoolean("on")
                            val map = (Shields.toKotlin(m) as? Map<*, *>)?.mapKeys { "${it.key}" }?.toMutableMap() ?: mutableMapOf()
                            map["readerable"] = true
                            emit(tab, "onReader", map)
                        }
                    }
                }

                override fun onDisconnect(port: WebExtension.Port) {
                    if (tab.readerPort !== port) return
                    tab.readerPort = null
                    tab.readerOn = false
                    emit(tab, "onReader", mapOf("readerable" to false, "on" to false))
                }
            })
        }
    }

    private fun readerSend(tab: Tab, type: String, style: Map<String, Any?>?): Boolean {
        val p = tab.readerPort ?: return false
        val msg = JSONObject().put("type", type)
        if (style != null) msg.put("style", JSONObject(style))
        return try {
            p.postMessage(msg)
            true
        } catch (e: Exception) {
            tab.readerPort = null
            false
        }
    }

    private fun forgetMedia(tab: Tab) {
        tab.media = null
        tab.mediaActive = false
        tab.playing = false
        tab.mediaPorts.clear()
        tab.readerPort = null
        tab.readerOn = false
        dark.detach(tab.session)
    }

    /** Switches [tab] to the desktop or mobile site; true if it changed. */
    private fun applyDesktop(tab: Tab, on: Boolean): Boolean {
        if (tab.desktop == on) return false
        tab.desktop = on
        tab.session.settings.userAgentMode =
            if (on) GeckoSessionSettings.USER_AGENT_MODE_DESKTOP else GeckoSessionSettings.USER_AGENT_MODE_MOBILE
        tab.session.settings.viewportMode =
            if (on) GeckoSessionSettings.VIEWPORT_MODE_DESKTOP else GeckoSessionSettings.VIEWPORT_MODE_MOBILE
        return true
    }

    /** Built-in (Rust) keyboard instead of the system one (PLAN.md 3.9). */
    private var builtInKeyboard = true

    private val inputManager = runtimeContext.getSystemService(android.content.Context.INPUT_SERVICE) as InputManager

    /**
     * A real typing keyboard is attached (USB, Bluetooth, keyboard cover).
     * Asked from the input devices themselves: the app's Configuration can
     * stay stale after a keyboard is unplugged.
     */
    private fun physicalKeyboard(): Boolean = InputDevice.getDeviceIds().any { id ->
        val d = InputDevice.getDevice(id) ?: return@any false
        val external = Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || d.isExternal
        !d.isVirtual && external && d.isEnabledCompat() &&
            d.keyboardType == InputDevice.KEYBOARD_TYPE_ALPHABETIC &&
            (d.sources and InputDevice.SOURCE_KEYBOARD) == InputDevice.SOURCE_KEYBOARD
    }

    private fun InputDevice.isEnabledCompat() =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.O_MR1 || isEnabled

    private var lastPhysical: Boolean? = null

    /** Tells Flutter when a keyboard comes or goes. */
    private val keyboardListener = object : InputManager.InputDeviceListener {
        override fun onInputDeviceAdded(deviceId: Int) = keyboardChanged()
        override fun onInputDeviceRemoved(deviceId: Int) = keyboardChanged()
        override fun onInputDeviceChanged(deviceId: Int) = keyboardChanged()
    }

    private fun keyboardChanged() {
        val now = physicalKeyboard()
        if (now == lastPhysical) return
        lastPhysical = now
        // A page input that has focus asks again for the right keyboard.
        selected?.let { tabs[it] }?.let { t ->
            t.input = null
            if (now) emit(t, "onKeyboard", false)
        }
        channel.invokeMethod("onPhysicalKeyboard", mapOf("value" to now))
    }

    private fun useBuiltIn() = builtInKeyboard && !physicalKeyboard()

    private val channel = MethodChannel(messenger, "bacchus/browser")
    private val tabs = LinkedHashMap<Int, Tab>()
    private var nextId = 1
    private var selected: Int? = null
    private var view: GeckoView? = null
    private val appContext = runtimeContext
    private val downloads = Downloads(runtimeContext) { m, a -> channel.invokeMethod(m, a) }
    private val executor by lazy { GeckoWebExecutor(runtime) }
    private val dark = DarkMode.get(runtime).also { it.onStatus = { status -> channel.invokeMethod("onDarkStatus", status) } }
    private val ubo = Ubo(runtime)
    private val shields = Shields.get(runtime).also { it.onStatus = { status -> channel.invokeMethod("onShieldsStatus", status) } }

    init {
        channel.setMethodCallHandler(this)
        lastPhysical = physicalKeyboard()
        inputManager.registerInputDeviceListener(keyboardListener, android.os.Handler(android.os.Looper.getMainLooper()))
        shields.start()
        dark.start()
        MediaHub.control = hubControl
        // Saved logins come from the vault in the Rust core, through Flutter.
        // Nothing is stored by Gecko itself.
        runtime.autocompleteStorageDelegate = object : Autocomplete.StorageDelegate {
            override fun onLoginFetch(domain: String): GeckoResult<Array<Autocomplete.LoginEntry>> {
                val answer = GeckoResult<Array<Autocomplete.LoginEntry>>()
                main.post {
                    channel.invokeMethod(
                        "loginFetch",
                        mapOf("tab" to -1, "value" to domain),
                        object : MethodChannel.Result {
                            override fun success(result: Any?) {
                                val list = (result as? List<*>).orEmpty().mapNotNull { it as? Map<*, *> }
                                answer.complete(list.map(::loginEntry).toTypedArray())
                            }

                            override fun error(code: String, msg: String?, details: Any?) = answer.complete(emptyArray())
                            override fun notImplemented() = answer.complete(emptyArray())
                        },
                    )
                }
                return answer
            }
        }
    }

    private val main = android.os.Handler(android.os.Looper.getMainLooper())

    private fun loginEntry(m: Map<*, *>): Autocomplete.LoginEntry =
        Autocomplete.LoginEntry.Builder()
            .guid(m["id"]?.toString())
            .origin(m["origin"] as? String ?: "")
            // Empty matches any form action (a login form often posts to
            // another host, e.g. accounts.example.com).
            .formActionOrigin("")
            .username(m["username"] as? String ?: "")
            .password(m["password"] as? String ?: "")
            .build()

    /**
     * A tab restored from a saved session. Only its session object exists
     * until it is first selected or used, so restoring many tabs is cheap.
     */
    private fun restoredTab(state: String, url: String?): Tab {
        val tab = newTab(private = false, open = false)
        tab.pendingState = state
        tab.url = url
        return tab
    }

    /** Opens a lazily restored tab and applies its saved state. */
    private fun ensureOpen(tab: Tab) {
        if (tab.session.isOpen) return
        tab.session.open(runtime)
        val state = tab.pendingState
        tab.pendingState = null
        val restored = state?.let {
            try {
                GeckoSession.SessionState.fromString(it)
            } catch (e: Exception) {
                null
            }
        }
        if (restored != null) {
            tab.session.restoreState(restored)
        } else {
            tab.url?.takeIf { it.isNotBlank() }?.let { tab.session.loadUri(it) }
        }
    }

    private fun newTab(private: Boolean, open: Boolean = true): Tab {
        val settings = GeckoSessionSettings.Builder()
            .usePrivateMode(private)
            .useTrackingProtection(true)
        if (private) settings.contextId("private-" + UUID.randomUUID())
        val session = GeckoSession(settings.build())
        val tab = Tab(nextId++, private, session)
        wire(tab)
        shields.attach(session) { count -> emit(tab, "onBlocked", count) }
        dark.attach(session, mapOf("bacchus" to mediaDelegate(tab), "bacchus_reader" to readerDelegate(tab)))
        if (open) session.open(runtime)
        tabs[tab.id] = tab
        return tab
    }

    private fun wire(tab: Tab) {
        val s = tab.session
        // Text input: with the built-in keyboard, the system keyboard is never
        // asked to show; Flutter draws the Rust keyboard and sends text back
        // through an InputConnection, like an IME would.
        val systemInput: GeckoSession.TextInputDelegate? = s.textInput.getDelegate()
        s.textInput.setDelegate(object : GeckoSession.TextInputDelegate {
            override fun restartInput(session: GeckoSession, reason: Int) {
                tab.input = null
                systemInput?.restartInput(session, reason)
            }

            override fun showSoftInput(session: GeckoSession) {
                if (useBuiltIn()) {
                    tab.input = session.textInput.onCreateInputConnection(EditorInfo())
                    emit(tab, "onKeyboard", true)
                } else {
                    systemInput?.showSoftInput(session)
                }
            }

            override fun hideSoftInput(session: GeckoSession) {
                tab.input = null
                emit(tab, "onKeyboard", false)
                systemInput?.hideSoftInput(session)
            }

            override fun updateSelection(session: GeckoSession, selStart: Int, selEnd: Int, compositionStart: Int, compositionEnd: Int) {
                systemInput?.updateSelection(session, selStart, selEnd, compositionStart, compositionEnd)
            }

            override fun updateExtractedText(
                session: GeckoSession,
                request: android.view.inputmethod.ExtractedTextRequest,
                text: android.view.inputmethod.ExtractedText,
            ) {
                systemInput?.updateExtractedText(session, request, text)
            }

            override fun updateCursorAnchorInfo(session: GeckoSession, info: android.view.inputmethod.CursorAnchorInfo) {
                systemInput?.updateCursorAnchorInfo(session, info)
            }
        })
        s.progressDelegate = object : GeckoSession.ProgressDelegate {
            override fun onPageStart(session: GeckoSession, url: String) {
                tab.url = url
                emit(tab, "onPageStart", url)
            }

            override fun onPageStop(session: GeckoSession, success: Boolean) =
                emit(tab, "onPageStop", success)

            override fun onProgressChange(session: GeckoSession, progress: Int) =
                emit(tab, "onProgress", progress)

            // Back/forward history and scroll, for session restore. Private
            // tabs are never saved.
            override fun onSessionStateChange(session: GeckoSession, sessionState: GeckoSession.SessionState) {
                if (!tab.private) emit(tab, "onSessionState", sessionState.toString())
            }
        }
        // What Gecko's own tracking protection blocks, with its category,
        // in the log (BacchusBlocked) so a wrongly blocked site can be traced.
        s.contentBlockingDelegate = object : org.mozilla.geckoview.ContentBlocking.Delegate {
            override fun onContentBlocked(session: GeckoSession, event: org.mozilla.geckoview.ContentBlocking.BlockEvent) {
                android.util.Log.i(
                    "BacchusBlocked",
                    "${event.uri.take(120)} anti=${event.antiTrackingCategory} safe=${event.safeBrowsingCategory} " +
                        "cookie=${event.cookieBehaviorCategory} blocking=${event.isBlocking}",
                )
            }
        }
        s.navigationDelegate = object : GeckoSession.NavigationDelegate {
            // Gecko's own page for a failed load is kept; the reason is
            // logged (category and code) so failures can be traced.
            override fun onLoadError(
                session: GeckoSession,
                uri: String?,
                error: org.mozilla.geckoview.WebRequestError,
            ): GeckoResult<String>? {
                android.util.Log.w(
                    "BacchusLoad",
                    "load error ${uri?.take(120)} category=${error.category} code=${error.code} ${error.message}",
                )
                emit(tab, "onLoadError", mapOf("url" to (uri ?: ""), "category" to error.category, "code" to error.code))
                return null
            }

            // The address actually shown: after redirects, the https upgrade,
            // query stripping, and same-document navigations (YouTube).
            override fun onLocationChange(
                session: GeckoSession,
                url: String?,
                perms: List<GeckoSession.PermissionDelegate.ContentPermission>,
                hasUserGesture: Boolean,
            ) {
                if (url == null) return
                tab.url = url
                emit(tab, "onLocation", url)
            }

            override fun onCanGoBack(session: GeckoSession, canGoBack: Boolean) =
                emit(tab, "onCanGoBack", canGoBack)

            override fun onCanGoForward(session: GeckoSession, canGoForward: Boolean) =
                emit(tab, "onCanGoForward", canGoForward)

            // Top-level loads: Flutter checks them against the local lists.
            override fun onLoadRequest(
                session: GeckoSession,
                request: GeckoSession.NavigationDelegate.LoadRequest,
            ): GeckoResult<AllowOrDeny>? {
                val uri = request.uri
                if (!(uri.startsWith("http://") || uri.startsWith("https://"))) return null
                val answer = GeckoResult<AllowOrDeny>()
                channel.invokeMethod(
                    "checkLoad",
                    mapOf("tab" to tab.id, "value" to uri),
                    object : MethodChannel.Result {
                        override fun success(result: Any?) {
                            // A bool, or {allow, desktop}: desktop says which
                            // site this address should get (remembered per site).
                            val m = result as? Map<*, *>
                            val allow = if (m != null) m["allow"] != false else result != false
                            val desktop = m?.get("desktop") as? Boolean
                            if (allow && desktop != null && desktop != tab.desktop) {
                                // The user agent must change before the request
                                // goes out: stop this load and start it again.
                                applyDesktop(tab, desktop)
                                answer.complete(AllowOrDeny.DENY)
                                main.post { tab.session.loadUri(uri) }
                                return
                            }
                            answer.complete(if (allow) AllowOrDeny.ALLOW else AllowOrDeny.DENY)
                        }

                        // Never block browsing because the check itself failed.
                        override fun error(code: String, msg: String?, details: Any?) =
                            answer.complete(AllowOrDeny.ALLOW)

                        override fun notImplemented() = answer.complete(AllowOrDeny.ALLOW)
                    },
                )
                return answer
            }

            // window.open / target=_blank, including ones from a click.
            override fun onNewSession(session: GeckoSession, uri: String): GeckoResult<GeckoSession>? {
                reportPopup(tab, uri)
                return null
            }
        }
        // Site permissions. Without a delegate Gecko's requests fail, which
        // also blocked sound started by a tap. Autoplay as in Firefox's
        // "Block audio only": silent video may start by itself, sound only
        // from a tap. Everything else (location, notifications, camera,
        // storage access...) is refused: Bacchus doesn't hand them to sites.
        s.permissionDelegate = object : GeckoSession.PermissionDelegate {
            override fun onContentPermissionRequest(
                session: GeckoSession,
                perm: GeckoSession.PermissionDelegate.ContentPermission,
            ): GeckoResult<Int> = GeckoResult.fromValue(
                if (perm.permission == GeckoSession.PermissionDelegate.PERMISSION_AUTOPLAY_INAUDIBLE) {
                    GeckoSession.PermissionDelegate.ContentPermission.VALUE_ALLOW
                } else {
                    GeckoSession.PermissionDelegate.ContentPermission.VALUE_DENY
                },
            )
        }
        // Translation: Gecko says when a page is in another language, and how
        // translating it goes. Models download once per language.
        s.setTranslationsSessionDelegate(object : TranslationsController.SessionTranslation.Delegate {
            override fun onOfferTranslate(session: GeckoSession) =
                emit(tab, "onTranslate", mapOf("offer" to true))

            override fun onExpectedTranslate(session: GeckoSession) =
                emit(tab, "onTranslate", mapOf("expected" to true))

            override fun onTranslationStateChange(
                session: GeckoSession,
                translationState: TranslationsController.SessionTranslation.TranslationState?,
            ) = emit(tab, "onTranslate", Translation.state(translationState))
        })
        // Sound: which tabs play, for the mixer and the media notification.
        s.mediaSessionDelegate = object : MediaSession.Delegate {
            override fun onActivated(session: GeckoSession, mediaSession: MediaSession) {
                tab.media = mediaSession
                tab.mediaActive = true
                if (tab.muted) mediaSession.muteAudio(true)
                mediaChanged(tab)
            }

            override fun onDeactivated(session: GeckoSession, mediaSession: MediaSession) {
                tab.mediaActive = false
                tab.playing = false
                mediaChanged(tab)
            }

            override fun onMetadata(session: GeckoSession, mediaSession: MediaSession, meta: MediaSession.Metadata) {
                tab.mediaTitle = meta.title ?: ""
                mediaChanged(tab)
            }

            override fun onPlay(session: GeckoSession, mediaSession: MediaSession) {
                tab.media = mediaSession
                tab.mediaActive = true
                tab.playing = true
                tab.playedAt = System.currentTimeMillis()
                if (!mediaMultiple) {
                    tabs.values.filter { it !== tab && it.playing }.forEach { it.media?.pause() }
                }
                mediaChanged(tab)
            }

            override fun onPause(session: GeckoSession, mediaSession: MediaSession) {
                tab.playing = false
                mediaChanged(tab)
            }

            override fun onStop(session: GeckoSession, mediaSession: MediaSession) {
                tab.playing = false
                mediaChanged(tab)
            }
        }
        s.contentDelegate = object : GeckoSession.ContentDelegate {
            override fun onTitleChange(session: GeckoSession, title: String?) =
                emit(tab, "onTitle", title ?: "")

            override fun onExternalResponse(session: GeckoSession, response: WebResponse) =
                downloads.start(tab.id, tab.private, response)

            // Long-press (or right-click) on a link, image or media.
            override fun onContextMenu(
                session: GeckoSession,
                screenX: Int,
                screenY: Int,
                element: GeckoSession.ContentDelegate.ContextElement,
            ) {
                emit(
                    tab,
                    "onContextMenu",
                    mapOf(
                        "link" to element.linkUri,
                        "src" to element.srcUri,
                        "type" to when (element.type) {
                            GeckoSession.ContentDelegate.ContextElement.TYPE_IMAGE -> "image"
                            GeckoSession.ContentDelegate.ContextElement.TYPE_VIDEO -> "video"
                            GeckoSession.ContentDelegate.ContextElement.TYPE_AUDIO -> "audio"
                            else -> "none"
                        },
                        "title" to element.title,
                        "alt" to element.altText,
                    ),
                )
            }
        }
        s.promptDelegate = object : GeckoSession.PromptDelegate {
            // Popups opened without a user gesture.
            override fun onPopupPrompt(session: GeckoSession, prompt: PopupPrompt): GeckoResult<PromptResponse> {
                reportPopup(tab, prompt.targetUri ?: "")
                return GeckoResult.fromValue(prompt.confirm(AllowOrDeny.DENY))
            }

            // A login form was submitted: Flutter offers to save it in the vault.
            override fun onLoginSave(
                session: GeckoSession,
                request: GeckoSession.PromptDelegate.AutocompleteRequest<Autocomplete.LoginSaveOption>,
            ): GeckoResult<PromptResponse> {
                request.options.firstOrNull()?.value?.let { l ->
                    emit(
                        tab,
                        "onLoginSave",
                        mapOf(
                            "origin" to (l.origin.ifBlank { tab.url ?: "" }),
                            "username" to (l.username ?: ""),
                            "password" to (l.password ?: ""),
                            "guid" to l.guid,
                        ),
                    )
                }
                return GeckoResult.fromValue(request.dismiss())
            }

            // Several saved logins fit: Flutter asks which one.
            override fun onLoginSelect(
                session: GeckoSession,
                request: GeckoSession.PromptDelegate.AutocompleteRequest<Autocomplete.LoginSelectOption>,
            ): GeckoResult<PromptResponse> {
                // Never fill in private tabs.
                if (tab.private) return GeckoResult.fromValue(request.dismiss())
                val answer = GeckoResult<PromptResponse>()
                val options = request.options.map { mapOf("guid" to it.value.guid, "username" to it.value.username) }
                channel.invokeMethod(
                    "loginSelect",
                    mapOf("tab" to tab.id, "value" to options),
                    object : MethodChannel.Result {
                        override fun success(result: Any?) {
                            val chosen = request.options.firstOrNull { it.value.guid == result?.toString() }
                            answer.complete(if (chosen != null) request.confirm(chosen) else request.dismiss())
                        }

                        override fun error(code: String, msg: String?, details: Any?) = answer.complete(request.dismiss())
                        override fun notImplemented() = answer.complete(request.dismiss())
                    },
                )
                return answer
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
        ensureOpen(tab)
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
        inputManager.unregisterInputDeviceListener(keyboardListener)
        downloads.discardAll()
        channel.setMethodCallHandler(null)
        view?.releaseSession()
        tabs.values.forEach { shields.detach(it.session); forgetMedia(it); it.session.close() }
        tabs.clear()
        if (MediaHub.control === hubControl) {
            MediaHub.control = null
            MediaHub.update(appContext, null)
        }
    }

    /** A keyboard shortcut from MainActivity, for the selected tab. */
    fun shortcut(action: String) {
        channel.invokeMethod("onShortcut", mapOf("tab" to (selected ?: -1), "value" to action))
    }

    /** The media notification was tapped: show the tab that plays. */
    fun showTab(id: Int) {
        if (tabs.containsKey(id)) channel.invokeMethod("onShortcut", mapOf("tab" to id, "value" to "select:$id"))
    }

    /** Pull to refresh on the page: [progress] 0..1+, or released. */
    fun pull(progress: Double) {
        channel.invokeMethod("onPull", mapOf("tab" to (selected ?: -1), "value" to progress))
    }

    fun pullRelease(refresh: Boolean) {
        channel.invokeMethod("onPullRelease", mapOf("tab" to (selected ?: -1), "value" to refresh))
    }

    /** Pull distance in dp; 0 = off. */
    var pullDistanceDp = 120
        private set

    /** The page as a PDF (for Save as and Print). */
    fun pagePdf(tabId: Int?, done: (java.io.InputStream?, String?) -> Unit) {
        val tab = (tabId ?: selected)?.let { tabs[it] }
            ?: return done(null, "no tab")
        ensureOpen(tab)
        try {
            tab.session.saveAsPdf().accept({ done(it, null) }, { done(null, it?.message ?: "failed") })
        } catch (e: Exception) {
            done(null, e.message)
        }
    }

    /** Scales a capture to 360 px wide (keeping its top part, the size of a
     *  card) and compresses it. */
    private fun previewJpeg(bmp: android.graphics.Bitmap): ByteArray {
        val w = 360
        val scale = w.toFloat() / bmp.width
        val fullH = (bmp.height * scale).toInt().coerceAtLeast(1)
        val h = minOf(fullH, (w * 1.4f).toInt())
        val out = android.graphics.Bitmap.createBitmap(w, h, android.graphics.Bitmap.Config.RGB_565)
        val c = android.graphics.Canvas(out)
        c.scale(scale, scale)
        c.drawBitmap(bmp, 0f, 0f, android.graphics.Paint(android.graphics.Paint.FILTER_BITMAP_FLAG))
        val buf = java.io.ByteArrayOutputStream()
        out.compress(android.graphics.Bitmap.CompressFormat.JPEG, 70, buf)
        out.recycle()
        return buf.toByteArray()
    }

    private fun emit(tab: Tab, method: String, arg: Any?) {
        channel.invokeMethod(method, mapOf("tab" to tab.id, "value" to arg))
    }

    private fun target(call: MethodCall): Tab? =
        (call.argument<Int>("tab") ?: selected)?.let { tabs[it] }?.also { ensureOpen(it) }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "newTab" -> {
                val private = call.argument<Boolean>("private") == true
                val state = call.argument<String>("state")?.takeIf { it.isNotBlank() && !private }
                val url = call.argument<String>("url")?.takeIf { it.isNotBlank() }
                val tab = if (state != null) restoredTab(state, url) else newTab(private)
                if (call.argument<Boolean>("desktop") == true) applyDesktop(tab, true)
                if (call.argument<Boolean>("select") != false) select(tab.id)
                if (state == null) url?.let { tab.session.loadUri(it) }
                result.success(tab.id)
            }
            "closeTab" -> {
                val id = call.argument<Int>("tab")
                val tab = id?.let { tabs.remove(it) }
                if (tab != null) {
                    if (view?.session === tab.session) view?.releaseSession()
                    shields.detach(tab.session)
                    forgetMedia(tab)
                    tab.session.close()
                    if (selected == id) selected = null
                    refreshNotification()
                }
                result.success(tab != null)
            }
            // A small JPEG of the tab on screen, for the tab cards. Only the
            // tab being shown can be captured; kept in memory by Flutter.
            "tabPreview" -> {
                val tab = target(call)
                val v = view
                if (tab == null || v == null || v.session !== tab.session || v.width <= 0 || v.height <= 0) {
                    return result.success(null)
                }
                try {
                    v.capturePixels().accept({ bmp ->
                        if (bmp == null) return@accept result.success(null)
                        Thread {
                            val bytes = try {
                                previewJpeg(bmp)
                            } catch (e: Exception) {
                                null
                            } finally {
                                bmp.recycle()
                            }
                            android.os.Handler(android.os.Looper.getMainLooper()).post { result.success(bytes) }
                        }.start()
                    }, { _ -> result.success(null) })
                } catch (e: Exception) {
                    result.success(null)
                }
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
            "find" -> {
                val tab = target(call) ?: return result.error("no_tab", "no tab", null)
                val text = call.argument<String>("text")
                var flags = 0
                if (call.argument<Boolean>("backwards") == true) flags = flags or GeckoSession.FINDER_FIND_BACKWARDS
                try {
                    tab.session.finder.displayFlags = GeckoSession.FINDER_DISPLAY_HIGHLIGHT_ALL or
                        GeckoSession.FINDER_DISPLAY_DRAW_LINK_OUTLINE
                    tab.session.finder.find(text?.ifEmpty { null }, flags).accept(
                        { r -> result.success(mapOf("found" to (r?.found == true), "current" to (r?.current ?: 0), "total" to (r?.total ?: 0))) },
                        { e -> result.error("find", e?.message, null) },
                    )
                } catch (e: Exception) {
                    result.error("find", e.message, null)
                }
            }
            // Desktop site on or off, then the page again: [url] (e.g. the
            // address without "m.") or a reload.
            "setDesktop" -> {
                val tab = target(call) ?: return result.error("no_tab", "no tab", null)
                applyDesktop(tab, call.argument<Boolean>("on") == true)
                val url = call.argument<String>("url")?.takeIf { it.isNotBlank() }
                if (url != null) tab.session.loadUri(url) else tab.session.reload()
                result.success(tab.desktop)
            }
            // ---- translation ----
            in Translation.SESSION_METHODS -> {
                val tab = tabs[call.argument<Int>("tab") ?: -1] ?: return result.error("no_tab", "no tab", null)
                Translation.session(tab.session, call, result)
            }
            in Translation.RUNTIME_METHODS -> Translation.runtime(call, result)
            // ---- reader view ----
            "readerShow", "readerStyle", "readerHide", "readerState" -> {
                val tab = tabs[call.argument<Int>("tab") ?: -1] ?: return result.error("no_tab", "no tab", null)
                val type = when (call.method) {
                    "readerShow" -> "show"
                    "readerStyle" -> "style"
                    "readerHide" -> "hide"
                    else -> "state?"
                }
                result.success(readerSend(tab, type, call.argument<Map<String, Any?>>("style")))
            }
            // ---- audio mixer ----
            "mediaVolume" -> {
                val tab = tabs[call.argument<Int>("tab") ?: -1] ?: return result.error("no_tab", "no tab", null)
                tab.volume = (call.argument<Int>("volume") ?: 100).coerceIn(0, 100)
                sendVolume(tab)
                emit(tab, "onMedia", mediaState(tab))
                result.success(null)
            }
            "mediaMute" -> {
                val tab = tabs[call.argument<Int>("tab") ?: -1] ?: return result.error("no_tab", "no tab", null)
                tab.muted = call.argument<Boolean>("muted") == true
                tab.media?.muteAudio(tab.muted)
                sendVolume(tab)
                emit(tab, "onMedia", mediaState(tab))
                result.success(null)
            }
            "mediaControl" -> {
                val tab = tabs[call.argument<Int>("tab") ?: -1] ?: return result.error("no_tab", "no tab", null)
                mediaControl(tab, call.argument<String>("action") ?: "")
                result.success(null)
            }
            "mediaPauseAll" -> {
                tabs.values.filter { it.playing }.forEach { it.media?.pause() }
                result.success(null)
            }
            "mediaConfig" -> {
                mediaMultiple = call.argument<Boolean>("multiple") == true
                mediaBackground = call.argument<Boolean>("background") != false
                MediaHub.floating = call.argument<String>("floating") ?: "app"
                MediaHub.now?.let { MediaService.refresh(appContext) }
                refreshNotification()
                result.success(null)
            }
            // Asks each media frame of the tab to report (self-test, smoke).
            "mediaReport" -> {
                val tab = tabs[call.argument<Int>("tab") ?: -1] ?: return result.error("no_tab", "no tab", null)
                val ask = JSONObject().put("type", "report?")
                tab.mediaPorts.toList().forEach { p -> try { p.postMessage(ask) } catch (_: Exception) {} }
                result.success(tab.mediaPorts.size)
            }
            // What the notification would show (self-test).
            "mediaNotice" -> result.success(
                MediaHub.describe(
                    call.argument<Boolean>("private") == true,
                    call.argument<String>("title") ?: "",
                    call.argument<String>("site") ?: "",
                ),
            )
            "canDrawOverlays" -> result.success(android.provider.Settings.canDrawOverlays(appContext))
            "askOverlay" -> {
                try {
                    appContext.startActivity(
                        android.content.Intent(
                            android.provider.Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                            android.net.Uri.parse("package:" + appContext.packageName),
                        ).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK),
                    )
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            }
            "findClear" -> {
                target(call)?.session?.finder?.clear()
                result.success(null)
            }
            "setPullDistance" -> {
                pullDistanceDp = (call.argument<Int>("dp") ?: 120).coerceIn(0, 400)
                result.success(null)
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
            "downloadCancel" -> { call.argument<Int>("id")?.let(downloads::cancel); result.success(null) }
            "downloadDiscard" -> { call.argument<Int>("id")?.let(downloads::discard); result.success(null) }
            "fetch" -> fetch(call, result)
            // One engine at a time: uBO is enabled before Shields stands
            // down, and disabled after Shields takes over again.
            "blockingEngine" -> {
                val useUbo = call.argument<String>("engine") == "ubo"
                if (!useUbo) shields.setEngine("shields")
                ubo.setEnabled(useUbo) { err ->
                    main.post {
                        if (useUbo) shields.setEngine(if (err == null) "ubo" else "shields")
                        result.success(mapOf("engine" to (if (useUbo && err == null) "ubo" else "shields"), "error" to err))
                    }
                }
            }
            "uboDashboard" -> result.success(ubo.dashboardUrl)
            "shieldsConfig" -> {
                shields.configure(
                    call.argument<Boolean>("enabled") != false,
                    call.argument<List<String>>("shieldsOff") ?: emptyList(),
                )
                result.success(null)
            }
            // Burn: close every tab and clear all web data (cookies, storage,
            // cache, permissions, logins state). Flutter wipes its own data.
            "burn" -> {
                view?.releaseSession()
                tabs.values.forEach { shields.detach(it.session); forgetMedia(it); it.session.close() }
                tabs.clear()
                selected = null
                refreshNotification()
                downloads.discardAll()
                runtime.storageController.clearData(StorageController.ClearFlags.ALL).accept(
                    { result.success(true) },
                    { e -> result.error("burn", e?.message, null) },
                )
            }
            "forgetSite" -> {
                val host = call.argument<String>("host") ?: return result.error("bad_args", "host", null)
                runtime.storageController.clearDataFromBaseDomain(host, StorageController.ClearFlags.ALL).accept(
                    { result.success(true) },
                    { e -> result.error("forget", e?.message, null) },
                )
            }
            "setBuiltInKeyboard" -> { builtInKeyboard = call.argument<Boolean>("on") != false; result.success(physicalKeyboard()) }
            "kbCommit", "kbDelete", "kbEnter", "kbBefore", "kbSelectBack" -> {
                val tab = target(call) ?: return result.success(false)
                val ic = tab.input ?: tab.session.textInput.onCreateInputConnection(EditorInfo())?.also { tab.input = it }
                if (ic == null) return result.success(false)
                // Gecko's input connection only takes calls on its own thread:
                // once the page view has had focus, Android moves it to a
                // background thread, and calls from here throw (so typing into
                // pages did nothing). Run them where an IME would.
                val main = android.os.Handler(android.os.Looper.getMainLooper())
                val icThread = ic.handler ?: main
                val text = call.argument<String>("text") ?: ""
                val method = call.method
                icThread.post {
                    val ok: Any = try {
                        when (method) {
                            "kbCommit" -> ic.commitText(text, 1)
                            // Backspace swipe: read the text before the caret
                            // once, then select back from that caret.
                            "kbBefore" -> {
                                val ex = ic.getExtractedText(android.view.inputmethod.ExtractedTextRequest(), 0)
                                tab.sweepCaret = ex?.let { it.startOffset + maxOf(it.selectionStart, it.selectionEnd) } ?: -1
                                ic.getTextBeforeCursor(1000, 0)?.toString() ?: ""
                            }
                            "kbSelectBack" -> {
                                val caret = tab.sweepCaret
                                val chars = call.argument<Int>("chars") ?: 0
                                caret >= 0 && ic.setSelection(caret, maxOf(0, caret - chars))
                            }
                            "kbDelete" -> {
                                val sel = ic.getSelectedText(0)
                                if (!sel.isNullOrEmpty()) ic.commitText("", 1) else ic.deleteSurroundingTextInCodePoints(1, 0)
                            }
                            else -> {
                                ic.sendKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER))
                                ic.sendKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_ENTER))
                            }
                        }
                    } catch (e: Exception) {
                        android.util.Log.w("BacchusKeyboard", "$method failed", e)
                        if (method == "kbBefore") "" else false
                    }
                    main.post { result.success(ok) }
                }
            }
            "darkConfig" -> {
                @Suppress("UNCHECKED_CAST")
                dark.configure((call.arguments as? Map<String, Any?>) ?: emptyMap())
                result.success(null)
            }
            "darkStatus" -> { dark.requestStatus(); result.success(null) }
            "shieldsUpdate" -> { shields.update(); result.success(null) }
            "shieldsStatus" -> { shields.requestStatus(); result.success(null) }
            "shieldsCheck" -> shields.check(
                call.argument<String>("url") ?: "",
                call.argument<String>("source") ?: "",
                call.argument<String>("type") ?: "script",
            ) { json -> main.post { result.success(json) } }
            "deviceInfo" -> result.success(
                mapOf(
                    "android" to Build.VERSION.RELEASE,
                    "sdk" to Build.VERSION.SDK_INT,
                    "device" to "${Build.MANUFACTURER} ${Build.MODEL}",
                    "abi" to (Build.SUPPORTED_ABIS.firstOrNull() ?: ""),
                    "gecko" to org.mozilla.geckoview.BuildConfig.MOZ_APP_VERSION,
                    "app" to BuildConfig.VERSION_NAME,
                    "dark_connected" to dark.connected,
                    "dark_error" to (dark.error ?: ""),
                    "ubo_bundled" to (appContext.assets.list("ubo")?.contains("manifest.json") == true),
                    "ubo_enabled" to ubo.enabled,
                    "ubo_error" to (ubo.error ?: ""),
                ),
            )
            else -> result.notImplemented()
        }
    }

    /** GET through Gecko (no cookies). Returns {status, body} as text. */
    private fun fetch(call: MethodCall, result: MethodChannel.Result) {
        val url = call.argument<String>("url")
        if (url.isNullOrBlank() || !url.startsWith("https://")) return result.error("bad_args", "https url required", null)
        val max = call.argument<Int>("maxBytes") ?: (32 * 1024 * 1024)
        val builder = WebRequest.Builder(url).method("GET")
        call.argument<Map<String, String>>("headers")?.forEach { (k, v) -> builder.header(k, v) }
        val main = android.os.Handler(android.os.Looper.getMainLooper())
        executor.fetch(builder.build(), GeckoWebExecutor.FETCH_FLAGS_ANONYMOUS).accept({ resp ->
            val response = resp ?: return@accept result.error("fetch", "no response", null)
            Thread {
                try {
                    val bytes = response.body?.use { input ->
                        val out = java.io.ByteArrayOutputStream()
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            val n = input.read(buf)
                            if (n < 0) break
                            out.write(buf, 0, n)
                            if (out.size() > max) throw IllegalStateException("response larger than $max bytes")
                        }
                        out.toByteArray()
                    } ?: ByteArray(0)
                    val body = bytes.toString(Charsets.UTF_8)
                    main.post { result.success(mapOf("status" to response.statusCode, "body" to body)) }
                } catch (e: Exception) {
                    main.post { result.error("fetch", e.message, null) }
                }
            }.start()
        }, { e -> result.error("fetch", e?.message ?: "failed", null) })
    }

    companion object {
        const val SELFTEST_PREFIX = "BACCHUS_SELFTEST:"
    }
}
