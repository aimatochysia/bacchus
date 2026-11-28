// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import android.content.Context
import java.io.File
import org.mozilla.geckoview.ContentBlocking
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.GeckoRuntimeSettings

/**
 * The single Gecko engine instance, created with Bacchus's hardened defaults
 * (see docs/PLAN.md section 2.1). Telemetry is never enabled: no telemetry
 * delegate and no crash handler are registered.
 */
object BacchusRuntime {
    @Volatile private var runtime: GeckoRuntime? = null

    fun get(context: Context): GeckoRuntime =
        runtime ?: synchronized(this) {
            runtime ?: GeckoRuntime.create(context.applicationContext, settings(context)).also { runtime = it }
        }

    /**
     * Gecko prefs with no typed GeckoView API, written to a config file Gecko
     * reads at startup. Rewritten on every launch so it always matches the app.
     */
    private val PREFS = linkedMapOf(
        // Strict anti-fingerprinting (PLAN.md 3.1c); relaxed per site later.
        "privacy.resistFingerprinting" to "true",
        "privacy.fingerprintingProtection" to "true",
        // Cookie banners: 1 = reject (PLAN.md 3.1a).
        "cookiebanners.service.mode" to "1",
        "cookiebanners.service.mode.privateBrowsing" to "1",
        // Trim cross-site referrers to the origin.
        "network.http.referer.XOriginTrimmingPolicy" to "2",
        // Don't leak the real IP through WebRTC (matters with a VPN).
        "media.peerconnection.ice.default_address_only" to "true",
        "media.peerconnection.ice.no_host" to "true",
        // No telemetry, no Google Safe Browsing, no background pings.
        "toolkit.telemetry.enabled" to "false",
        "toolkit.telemetry.unified" to "false",
        "datareporting.healthreport.uploadEnabled" to "false",
        "datareporting.policy.dataSubmissionEnabled" to "false",
        "browser.safebrowsing.malware.enabled" to "false",
        "browser.safebrowsing.phishing.enabled" to "false",
        "browser.safebrowsing.downloads.enabled" to "false",
        "browser.safebrowsing.downloads.remote.enabled" to "false",
        "network.captive-portal-service.enabled" to "false",
        "network.connectivity-service.enabled" to "false",
        "dom.push.enabled" to "false",
        "browser.send_pings" to "false",
        "beacon.enabled" to "false",
    )

    private fun writeConfig(context: Context): String {
        val yaml = buildString {
            appendLine("prefs:")
            PREFS.forEach { (k, v) -> appendLine("  $k: $v") }
        }
        val file = File(context.filesDir, "geckoview-config.yaml")
        file.writeText(yaml)
        return file.absolutePath
    }

    private fun settings(context: Context): GeckoRuntimeSettings {
        val blocking = ContentBlocking.Settings.Builder()
            .antiTracking(ContentBlocking.AntiTracking.STRICT)
            .enhancedTrackingProtectionLevel(ContentBlocking.EtpLevel.STRICT)
            // Total Cookie Protection: block trackers, partition everything else.
            .cookieBehavior(ContentBlocking.CookieBehavior.ACCEPT_FIRST_PARTY_AND_ISOLATE_OTHERS)
            .cookieBehaviorPrivateMode(ContentBlocking.CookieBehavior.ACCEPT_FIRST_PARTY_AND_ISOLATE_OTHERS)
            // Strip utm_*, fbclid, gclid and friends from URLs.
            .queryParameterStrippingEnabled(true)
            .queryParameterStrippingPrivateBrowsingEnabled(true)
            .build()

        return GeckoRuntimeSettings.Builder()
            .configFilePath(writeConfig(context))
            .contentBlocking(blocking)
            .allowInsecureConnections(GeckoRuntimeSettings.HTTPS_ONLY)
            .globalPrivacyControlEnabled(true)
            .remoteDebuggingEnabled(false)
            .aboutConfigEnabled(false)
            .consoleOutput(false)
            .build()
    }
}
