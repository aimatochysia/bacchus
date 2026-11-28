// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import android.content.Context
import android.view.View
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.mozilla.geckoview.GeckoView

/** Embeds a GeckoView in the Flutter widget tree (hybrid composition). */
class GeckoViewFactory(private val browser: BrowserChannel) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val view = GeckoView(context)
        browser.attach(view)
        return object : PlatformView {
            override fun getView(): View = view
            override fun dispose() = browser.detach(view)
        }
    }

    companion object {
        const val VIEW_TYPE = "bacchus/geckoview"
    }
}
