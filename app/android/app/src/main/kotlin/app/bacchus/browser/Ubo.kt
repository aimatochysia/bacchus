// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import org.mozilla.geckoview.GeckoResult
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.WebExtension
import org.mozilla.geckoview.WebExtensionController

/**
 * The bundled uBlock Origin (GPL-3.0, android assets/ubo, unpacked
 * from the official Firefox release by tool/build_shields.sh), as the
 * alternative blocking engine. Only installed once the user picks it, and
 * disabled again when they go back to Bacchus Shields, so exactly one engine
 * blocks at a time.
 */
class Ubo(private val runtime: GeckoRuntime) {
    private var extension: WebExtension? = null
    var error: String? = null
        private set
    var enabled = false
        private set

    /** Turns uBO on or off; [done] gets null or an error. */
    fun setEnabled(on: Boolean, done: (String?) -> Unit) {
        val controller = runtime.webExtensionController
        if (!on) {
            val ext = extension
            if (ext == null || !ext.metaData.enabled) {
                // Never installed this run: it may still be enabled from before.
                controller.list().accept({ list ->
                    val installed = list?.firstOrNull { it.id == ID }
                    if (installed == null || !installed.metaData.enabled) {
                        enabled = false
                        done(null)
                    } else {
                        disable(installed, done)
                    }
                }, { e -> done(e?.message ?: "list failed") })
            } else {
                disable(ext, done)
            }
            return
        }
        controller.ensureBuiltIn(URI, ID)
            .then { ext ->
                when {
                    ext == null -> GeckoResult.fromValue(null)
                    !ext.metaData.enabled -> controller.enable(ext, WebExtensionController.EnableSource.APP)
                    else -> GeckoResult.fromValue(ext)
                }
            }
            .then { ext ->
                if (ext == null || ext.metaData.allowedInPrivateBrowsing) {
                    GeckoResult.fromValue(ext)
                } else {
                    controller.setAllowedInPrivateBrowsing(ext, true)
                }
            }
            .accept({ ext ->
                extension = ext
                enabled = ext != null
                error = if (ext == null) "not installed" else null
                done(error)
            }, { e ->
                error = e?.message ?: "install failed"
                enabled = false
                done(error)
            })
    }

    private fun disable(ext: WebExtension, done: (String?) -> Unit) {
        runtime.webExtensionController.disable(ext, WebExtensionController.EnableSource.APP).accept({ off ->
            extension = off
            enabled = false
            done(null)
        }, { e ->
            error = e?.message ?: "disable failed"
            done(error)
        })
    }

    /** uBO's dashboard (lists, trusted sites, my filters), to open in a tab. */
    val dashboardUrl: String?
        get() = extension?.metaData?.let { m -> m.optionsPageUrl ?: (m.baseUrl + "dashboard.html") }

    companion object {
        const val ID = "uBlock0@raymondhill.net"
        const val URI = "resource://android/assets/ubo/"
    }
}
