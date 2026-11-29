// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.Icon
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.ImageView
import kotlin.math.abs

/**
 * What is playing, shared by the browser (BrowserChannel), the media
 * notification ([MediaService]) and the floating button over other apps.
 *
 * Private tabs never show their page title outside Bacchus: not in the
 * notification, not on the lock screen, not to other apps reading media
 * sessions.
 */
object MediaHub {
    /** The tab the notification is about. */
    data class Now(val tab: Int, val private: Boolean, val title: String, val site: String, val playing: Boolean)

    @Volatile var now: Now? = null
        private set

    /** Play, pause or stop from the notification: (tab, action). */
    var control: ((Int, String) -> Unit)? = null

    /** Floating button: "off", "app" (in Bacchus) or "everywhere". */
    var floating = "app"

    /** Bacchus is on screen (between the activity's onStart and onStop). */
    @Volatile var appVisible = true
        private set

    private val main = Handler(Looper.getMainLooper())

    /** What the notification and lock screen show for a tab. */
    fun describe(private: Boolean, title: String, site: String): Map<String, String> =
        if (private) {
            mapOf("title" to "Private tab", "text" to "Bacchus", "lockScreen" to "Playing in Bacchus")
        } else {
            mapOf(
                "title" to title.ifBlank { site.ifBlank { "Bacchus" } },
                "text" to if (site.isNotBlank() && site != title) site else "Bacchus",
                // The locked screen only says that something plays.
                "lockScreen" to "Playing in Bacchus",
            )
        }

    /** Shows, refreshes or (with null) removes the notification. */
    fun update(context: Context, next: Now?) {
        val before = now
        now = next
        if (next == null) {
            if (before != null) MediaService.stop(context)
        } else if (next != before) {
            MediaService.refresh(context)
        }
    }

    fun setAppVisible(context: Context, visible: Boolean) {
        appVisible = visible
        if (now != null) MediaService.refresh(context)
    }

    fun act(tab: Int, action: String) {
        main.post { control?.invoke(tab, action) }
    }
}

/**
 * Keeps audio going while Bacchus is in the background (Android stops a
 * process that plays without a foreground service) and shows the media
 * notification with play/pause and stop. With "Everywhere" it also shows
 * the floating mixer button over other apps.
 */
class MediaService : Service() {
    private var session: MediaSession? = null
    private var overlay: View? = null
    private var overlayParams: WindowManager.LayoutParams? = null
    private val main = Handler(Looper.getMainLooper())
    private val fade = Runnable { overlay?.animate()?.alpha(FADED)?.setDuration(400)?.start() }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        running = this
    }

    /** Shows what plays now, or stops; for a service that already runs. */
    private fun refreshNow() {
        val now = MediaHub.now
        if (now == null) {
            stopEverything()
            return
        }
        show(now)
        updateOverlay(now)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val now = MediaHub.now
        when (intent?.action) {
            ACTION_PLAY, ACTION_PAUSE, ACTION_STOP -> now?.let {
                MediaHub.act(it.tab, intent.action!!.removePrefix(PREFIX))
            }
        }
        if (now == null) {
            // Started with startForegroundService: Android wants a
            // notification first, even when there is nothing left to show.
            startForegroundCompat(builder().setSmallIcon(android.R.drawable.ic_media_pause).setContentTitle("Bacchus").build())
            stopEverything()
            return START_NOT_STICKY
        }
        show(now)
        updateOverlay(now)
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Bacchus was swiped away: its tabs are gone, so is the sound.
        stopEverything()
    }

    override fun onDestroy() {
        if (running === this) running = null
        removeOverlay()
        session?.release()
        session = null
        super.onDestroy()
    }

    private fun stopEverything() {
        removeOverlay()
        stopForegroundCompat()
        stopSelf()
    }

    private fun stopForegroundCompat() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }

    private fun mediaSession(): MediaSession =
        session ?: MediaSession(this, "Bacchus").also { s ->
            s.setCallback(object : MediaSession.Callback() {
                override fun onPlay() { MediaHub.now?.let { MediaHub.act(it.tab, "play") } }
                override fun onPause() { MediaHub.now?.let { MediaHub.act(it.tab, "pause") } }
                override fun onStop() { MediaHub.now?.let { MediaHub.act(it.tab, "stop") } }
            })
            s.isActive = true
            session = s
        }

    private fun show(now: MediaHub.Now) {
        val shown = MediaHub.describe(now.private, now.title, now.site)
        val s = mediaSession()
        s.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, shown["title"])
                .putString(MediaMetadata.METADATA_KEY_ARTIST, shown["text"])
                .build(),
        )
        s.setPlaybackState(
            PlaybackState.Builder()
                .setActions(PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_STOP)
                .setState(if (now.playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED, PlaybackState.PLAYBACK_POSITION_UNKNOWN, 1f)
                .build(),
        )
        val toggle = if (now.playing) {
            action(android.R.drawable.ic_media_pause, "Pause", ACTION_PAUSE)
        } else {
            action(android.R.drawable.ic_media_play, "Play", ACTION_PLAY)
        }
        val stop = action(android.R.drawable.ic_menu_close_clear_cancel, "Stop", ACTION_STOP)
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                .putExtra(EXTRA_OPEN, "tab:${now.tab}"),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        // What a locked screen shows: no title, no site.
        val public = builder()
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle("Bacchus")
            .setContentText(shown["lockScreen"])
            .build()
        val n = builder()
            .setSmallIcon(if (now.playing) android.R.drawable.ic_media_play else android.R.drawable.ic_media_pause)
            .setContentTitle(shown["title"])
            .setContentText(shown["text"])
            .setContentIntent(open)
            .setOngoing(now.playing)
            .setShowWhen(false)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(public)
            .setCategory(Notification.CATEGORY_TRANSPORT)
            .addAction(toggle)
            .addAction(stop)
            .setStyle(Notification.MediaStyle().setMediaSession(s.sessionToken).setShowActionsInCompactView(0, 1))
            .build()
        startForegroundCompat(n)
    }

    private fun startForegroundCompat(n: Notification) {
        ensureChannel()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
            } else {
                startForeground(NOTIFICATION_ID, n)
            }
        } catch (e: Exception) {
            // Android may refuse from the background; the sound goes on while
            // the process lives, the notification comes with the next change.
            Log.w(TAG, "foreground: ${e.message}")
        }
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(CHANNEL) != null) return
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, "Playing media", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Play and pause sound from Bacchus while it is in the background"
                setShowBadge(false)
                lockscreenVisibility = Notification.VISIBILITY_PRIVATE
            },
        )
    }

    private fun builder(): Notification.Builder =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

    private fun action(icon: Int, title: String, what: String): Notification.Action {
        val pi = PendingIntent.getService(
            this,
            what.hashCode(),
            Intent(this, MediaService::class.java).setAction(what),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return Notification.Action.Builder(Icon.createWithResource(this, icon), title, pi).build()
    }

    // ---- floating button over other apps ----

    private fun updateOverlay(now: MediaHub.Now) {
        val want = MediaHub.floating == "everywhere" && !MediaHub.appVisible && now.playing &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && Settings.canDrawOverlays(this)
        if (want) addOverlay() else removeOverlay()
    }

    @SuppressLint("ClickableViewAccessibility")
    private fun addOverlay() {
        if (overlay != null || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val density = resources.displayMetrics.density
        val size = (48 * density).toInt()
        val view = ImageView(this).apply {
            setImageResource(android.R.drawable.ic_lock_silent_mode_off)
            setColorFilter(0xFFFFFFFF.toInt())
            val pad = (12 * density).toInt()
            setPadding(pad, pad, pad, pad)
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(0xCC4A148C.toInt())
            }
            alpha = SHOWN
            contentDescription = "Bacchus audio mixer"
        }
        val params = WindowManager.LayoutParams(
            size,
            size,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = resources.displayMetrics.widthPixels - size
            y = resources.displayMetrics.heightPixels / 3
        }
        var downX = 0f
        var downY = 0f
        var startX = 0
        var startY = 0
        var moved = false
        view.setOnTouchListener { v, e ->
            when (e.action) {
                MotionEvent.ACTION_DOWN -> {
                    main.removeCallbacks(fade)
                    v.animate().cancel()
                    v.alpha = SHOWN
                    downX = e.rawX; downY = e.rawY
                    startX = params.x; startY = params.y
                    moved = false
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX - downX
                    val dy = e.rawY - downY
                    if (abs(dx) > 8 * density || abs(dy) > 8 * density) moved = true
                    if (moved) {
                        params.x = (startX + dx).toInt()
                        params.y = (startY + dy).toInt()
                        try { wm.updateViewLayout(v, params) } catch (_: Exception) {}
                    }
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    val width = resources.displayMetrics.widthPixels
                    if (moved) {
                        // Rest against the nearer side.
                        params.x = if (params.x + size / 2 < width / 2) 0 else width - size
                        params.y = params.y.coerceIn(0, resources.displayMetrics.heightPixels - size)
                        try { wm.updateViewLayout(v, params) } catch (_: Exception) {}
                    } else if (e.action == MotionEvent.ACTION_UP) {
                        openMixer()
                    }
                    main.postDelayed(fade, FADE_AFTER_MS)
                }
            }
            true
        }
        try {
            wm.addView(view, params)
            overlay = view
            overlayParams = params
            main.postDelayed(fade, FADE_AFTER_MS)
        } catch (e: Exception) {
            Log.w(TAG, "overlay: ${e.message}")
        }
    }

    private fun openMixer() {
        try {
            startActivity(
                Intent(this, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                    .putExtra(EXTRA_OPEN, "mixer"),
            )
        } catch (e: Exception) {
            Log.w(TAG, "open: ${e.message}")
        }
    }

    private fun removeOverlay() {
        main.removeCallbacks(fade)
        val v = overlay ?: return
        overlay = null
        overlayParams = null
        try {
            (getSystemService(Context.WINDOW_SERVICE) as WindowManager).removeView(v)
        } catch (_: Exception) {}
    }

    companion object {
        private const val TAG = "bacchus-media"
        private const val CHANNEL = "media"
        private const val NOTIFICATION_ID = 7
        private const val PREFIX = "app.bacchus.media."
        const val ACTION_PLAY = PREFIX + "play"
        const val ACTION_PAUSE = PREFIX + "pause"
        const val ACTION_STOP = PREFIX + "stop"
        private const val ACTION_REFRESH = PREFIX + "refresh"

        /** Intent extra for MainActivity: "mixer" or "tab:<id>". */
        const val EXTRA_OPEN = "bacchus_open"
        private const val SHOWN = 0.85f
        private const val FADED = 0.4f
        private const val FADE_AFTER_MS = 3000L

        /** The service while it runs (main thread only). */
        private var running: MediaService? = null
        private val mainHandler = Handler(Looper.getMainLooper())

        fun refresh(context: Context) {
            // Already running: update it directly. A new start from the
            // background is refused on Android 12+, and each start must be
            // followed by startForeground.
            if (Looper.myLooper() == Looper.getMainLooper()) {
                running?.let { it.refreshNow(); return }
            } else {
                mainHandler.post { refresh(context) }
                return
            }
            val intent = Intent(context, MediaService::class.java).setAction(ACTION_REFRESH)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: Exception) {
                // Not allowed from the background (Android 12+), unless the
                // service already runs; then the next change shows it.
                Log.w(TAG, "refresh: ${e.message}")
            }
        }

        fun stop(context: Context) {
            try {
                context.stopService(Intent(context, MediaService::class.java))
            } catch (_: Exception) {}
        }
    }
}
