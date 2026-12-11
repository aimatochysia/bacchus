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
        // Bounce-tracking protection (redirect trackers), as in Firefox strict.
        "privacy.bounceTrackingProtection.mode" to "1",
        // Partition network state (connections, Alt-Svc, HSTS) per site.
        "privacy.partition.network_state" to "true",
        "privacy.partition.serviceWorkers" to "true",
        // No speculative connections or prefetching to sites you didn't open.
        "network.prefetch-next" to "false",
        "network.dns.disablePrefetch" to "true",
        "network.predictor.enabled" to "false",
        "network.http.speculative-parallel-limit" to "0",
        // Memory-only cache (LibreWolf/Mullvad default): nothing cached on disk.
        "browser.cache.disk.enable" to "false",
        // TLS 0-RTT can be used to link sessions (disabled in Tor/Mullvad).
        "security.tls.enable_0rtt_data" to "false",
        // Always-encrypted DNS (decided): DNS-over-HTTPS only, no fallback to
        // the system resolver. Quad9 by default; a picker comes with Settings.
        "network.trr.mode" to "3",
        "network.trr.uri" to "\"https://dns.quad9.net/dns-query\"",
        "network.trr.custom_uri" to "\"https://dns.quad9.net/dns-query\"",
        "network.trr.bootstrapAddr" to "\"9.9.9.9\"",
        "network.trr.excluded-domains" to "\"local,localhost,lan,home.arpa\"",
        // Encrypted Client Hello hides the site name in TLS (works with DoH).
        "network.dns.echconfig.enabled" to "true",
        "network.dns.http3_echconfig.enabled" to "true",
        // Show punycode for look-alike domains (phishing).
        "network.IDN_show_punycode" to "true",
        "browser.send_pings" to "false",
        "beacon.enabled" to "false",
        // Saved logins fill only when picked (onLoginSelect), never on
        // page load without a tap.
        "signon.autofillForms" to "false",
        // On-device translation (Firefox's translator). Models are fetched
        // from Mozilla only when a language is first translated.
        "browser.translations.enable" to "true",
        // Human checks (Cloudflare Turnstile, reCAPTCHA, hCaptcha) are on
        // Gecko's tracker lists; Firefox lets them through with its remotely
        // updated "baseline" exceptions, which GeckoView here doesn't get.
        // Without this a Cloudflare check loops on "Just a moment..." and
        // then fails, and a reCAPTCHA never shows.
        "urlclassifier.trackingSkipURLs" to HUMAN_CHECKS,
        "urlclassifier.features.fingerprinting.skipURLs" to HUMAN_CHECKS,
        "urlclassifier.features.cryptomining.skipURLs" to HUMAN_CHECKS,
        "urlclassifier.features.socialtracking.skipURLs" to HUMAN_CHECKS,
        // Annotated trackers get no third-party cookies, and the checks need
        // theirs (Firefox exempts reCAPTCHA here too).
        "urlclassifier.trackingAnnotationSkipURLs" to HUMAN_CHECKS,
    )

    // Only the check frames and the hosts they talk to: Cloudflare's
    // challenge hosts (brunhild., hagen., ca1.cloudflarecaptcha.com and so
    // on), reCAPTCHA under its
    // paths on google.com and gstatic.com (the rest of Google stays
    // blocked where the lists block it), recaptcha.net, and hCaptcha.
    private const val HUMAN_CHECKS = "\"" +
        "*://challenges.cloudflare.com/*,*://*.challenges.cloudflare.com/*," +
        "*://*.cloudflarecaptcha.com/*," +
        "*://www.google.com/recaptcha/*,*://www.gstatic.com/recaptcha/*," +
        "*://www.recaptcha.net/*,*://recaptcha.net/*," +
        "*://hcaptcha.com/*,*://*.hcaptcha.com/*" +
        "\""

    private val STRIP_PARAMS = arrayOf(
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "utm_id",
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid",
        "twclid", "ttclid", "igshid", "li_fat_id", "mc_cid", "mc_eid", "_hsenc", "_hsmi",
        "mkt_tok", "oly_anon_id", "oly_enc_id", "s_cid", "vero_id", "wickedid",
        "rb_clickid", "__s", "_openstat", "epik", "srsltid",
    )

    private const val RFP_FILE = "rfp-exempt.txt"
    private val ALWAYS_EXEMPT = listOf("challenges.cloudflare.com")

    /** Hosts exempted from resistFingerprinting; read at engine start. */
    fun rfpExemptions(context: Context): List<String> =
        File(context.filesDir, RFP_FILE).takeIf { it.exists() }?.readLines()
            ?.map { it.trim().lowercase() }
            ?.filter { it.matches(Regex("^[a-z0-9.*-]+$")) }
            ?: emptyList()

    fun setRfpExemptions(context: Context, hosts: List<String>) {
        File(context.filesDir, RFP_FILE).writeText(hosts.joinToString("\n"))
    }

    private fun writeConfig(context: Context): String {
        // Cloudflare's challenge (Turnstile) runs in a frame from this host and
        // fails ("incompatible browser extension or network configuration")
        // when canvas, WebGL and the timezone are spoofed. Gecko exempts a
        // frame only when the tab's top-level main domain is exempt too, so
        // this takes effect on sites the user relaxed (shields.dart lists
        // their main domains) and the frame stays protected elsewhere.
        val exempt = (ALWAYS_EXEMPT + rfpExemptions(context)).distinct()
        val yaml = buildString {
            appendLine("prefs:")
            PREFS.forEach { (k, v) -> appendLine("  $k: $v") }
            // Sites where the user relaxed strict fingerprinting protection.
            if (exempt.isNotEmpty()) {
                appendLine("  privacy.resistFingerprinting.exemptedDomains: \"${exempt.joinToString(",")}\"")
            }
        }
        val file = File(context.filesDir, "geckoview-config.yaml")
        file.writeText(yaml)
        return file.absolutePath
    }

    private fun settings(context: Context): GeckoRuntimeSettings {
        val blocking = ContentBlocking.Settings.Builder()
            // Strict, minus Disconnect's "Content" list: it lists public CDNs
            // such as cdnjs and jsDelivr, so icon fonts (Font Awesome),
            // stylesheets and scripts that many sites load from them were
            // dropped and the sites broke (icons missing). Firefox's strict
            // mode leaves this list off too. Trackers on those CDNs are still
            // caught by Shields (EasyPrivacy and the uBlock lists).
            .antiTracking(ContentBlocking.AntiTracking.STRICT and ContentBlocking.AntiTracking.CONTENT.inv())
            .enhancedTrackingProtectionLevel(ContentBlocking.EtpLevel.STRICT)
            // Total Cookie Protection: block trackers, partition everything else.
            .cookieBehavior(ContentBlocking.CookieBehavior.ACCEPT_FIRST_PARTY_AND_ISOLATE_OTHERS)
            .cookieBehaviorPrivateMode(ContentBlocking.CookieBehavior.ACCEPT_FIRST_PARTY_AND_ISOLATE_OTHERS)
            // Strip utm_*, fbclid, gclid and friends from URLs.
            .queryParameterStrippingEnabled(true)
            .queryParameterStrippingPrivateBrowsingEnabled(true)
            // Gecko's built-in list is short; add the common trackers Brave strips.
            .queryParameterStrippingStripList(*STRIP_PARAMS)
            .build()

        return GeckoRuntimeSettings.Builder()
            .configFilePath(writeConfig(context))
            .contentBlocking(blocking)
            .allowInsecureConnections(GeckoRuntimeSettings.HTTPS_ONLY)
            .globalPrivacyControlEnabled(true)
            .remoteDebuggingEnabled(false)
            .aboutConfigEnabled(false)
            .consoleOutput(BuildConfig.DEV)
            .build()
    }
}
