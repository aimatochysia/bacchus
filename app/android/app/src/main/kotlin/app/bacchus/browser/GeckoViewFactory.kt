// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import android.annotation.SuppressLint
import android.content.Context
import android.view.MotionEvent
import android.view.View
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.mozilla.geckoview.GeckoView
import org.mozilla.geckoview.PanZoomController

/** Embeds a GeckoView in the Flutter widget tree (hybrid composition). */
class GeckoViewFactory(private val browser: BrowserChannel) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val view = PullGeckoView(context, browser)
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

/**
 * GeckoView with pull down to reload. A pull counts only when the page is
 * already at the top and doesn't handle the touch itself (maps, games): the
 * engine says so for each touch (InputResultDetail).
 */
@SuppressLint("ViewConstructor")
class PullGeckoView(context: Context, private val browser: BrowserChannel) : GeckoView(context) {
    private var startY = 0f
    private var canPull = false
    private var pulling = false

    private fun thresholdPx(): Float = browser.pullDistanceDp * resources.displayMetrics.density

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                startY = event.y
                canPull = false
                pulling = false
                if (browser.pullDistanceDp > 0) {
                    // Ask the engine how it handles this touch, instead of
                    // passing it on plainly.
                    onTouchEventForDetailResult(event).accept { d ->
                        if (d != null) {
                            val atTop = (d.scrollableDirections() and PanZoomController.SCROLLABLE_FLAG_TOP) == 0
                            val content = d.handledResult() == PanZoomController.INPUT_RESULT_HANDLED_CONTENT
                            val overscroll = (d.overscrollDirections() and PanZoomController.OVERSCROLL_FLAG_VERTICAL) != 0
                            canPull = atTop && !content && overscroll
                        }
                    }
                    return true
                }
            }
            MotionEvent.ACTION_POINTER_DOWN -> cancelPull()
            MotionEvent.ACTION_MOVE -> if (canPull && event.pointerCount == 1) {
                val dy = event.y - startY
                val t = thresholdPx()
                if (dy > 0 && t > 0) {
                    pulling = true
                    browser.pull((dy / t).toDouble())
                } else if (pulling) {
                    pulling = false
                    browser.pull(0.0)
                }
            }
            MotionEvent.ACTION_UP -> if (pulling) {
                val refresh = event.y - startY >= thresholdPx()
                pulling = false
                canPull = false
                browser.pullRelease(refresh)
            }
            MotionEvent.ACTION_CANCEL -> cancelPull()
        }
        return super.onTouchEvent(event)
    }

    private fun cancelPull() {
        canPull = false
        if (pulling) {
            pulling = false
            browser.pullRelease(false)
        }
    }
}
