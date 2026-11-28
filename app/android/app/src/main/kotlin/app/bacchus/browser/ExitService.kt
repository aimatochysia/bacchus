// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.IBinder
import android.util.Log
import org.mozilla.geckoview.StorageController
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * "Burn when leaving Bacchus": runs while the app is open, only to hear
 * when the user swipes it away from recent apps (onTaskRemoved). Then the
 * engine's cookies, site data and cache are cleared at once. The app's own
 * history, tabs and site settings are cleared by the Dart side the next
 * time Bacchus opens, before anything is shown (it burns on every start
 * while the setting is on, which also covers Android stopping this service
 * or the process first).
 */
class ExitService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_NOT_STICKY

    override fun onTaskRemoved(rootIntent: Intent?) {
        val done = CountDownLatch(1)
        try {
            BacchusRuntime.get(applicationContext).storageController
                .clearData(StorageController.ClearFlags.ALL)
                .accept({ done.countDown() }, { done.countDown() })
        } catch (e: Exception) {
            Log.w(TAG, "engine data not cleared: ${e.message}")
            done.countDown()
        }
        // The engine answers on its own thread; give it a few seconds.
        Thread {
            done.await(5, TimeUnit.SECONDS)
            java.io.File(cacheDir, "downloads").deleteRecursively()
            stopSelf()
        }.start()
    }

    companion object {
        private const val TAG = "BacchusExit"

        fun set(context: Context, on: Boolean) {
            val intent = Intent(context, ExitService::class.java)
            try {
                if (on) context.startService(intent) else context.stopService(intent)
            } catch (e: Exception) {
                // Not allowed from the background: the next start burns anyway.
                Log.w(TAG, "exit service: ${e.message}")
            }
        }
    }
}
