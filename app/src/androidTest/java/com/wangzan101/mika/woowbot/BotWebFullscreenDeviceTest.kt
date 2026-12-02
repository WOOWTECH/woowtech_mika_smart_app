package com.wangzan101.mika.woowbot

import android.view.View
import android.webkit.WebChromeClient
import android.widget.FrameLayout
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class BotWebFullscreenDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private fun onMain(block: () -> Unit) = instrumentation.runOnMainSync(block)
    private class Callback(val hidden: () -> Unit = {}) : WebChromeClient.CustomViewCallback {
        var count = 0
        override fun onCustomViewHidden() { count++; hidden() }
    }

    @Test fun showBackHideAndReentryAreOneShot() = onMain {
        val root = FrameLayout(instrumentation.targetContext)
        val owner = Any()
        val view = View(root.context)
        lateinit var controller: BotWebFullscreen
        val callback = Callback { controller.onHideCustomView(owner) }
        controller = BotWebFullscreen(root) { true }
        controller.onShowCustomView(owner, view, callback)
        assertEquals(1, root.childCount)
        assertSame(view, (root.getChildAt(0) as FrameLayout).getChildAt(0))
        assertTrue(controller.onBack())
        assertEquals(0, root.childCount)
        assertNull(view.parent)
        assertEquals(1, callback.count)
        controller.onHideCustomView(owner)
        assertFalse(controller.onBack())
        assertEquals(1, callback.count)
    }

    @Test fun rejectsIneligibleBusyAndAlreadyParentedViewsWithoutDisturbingActive() = onMain {
        val root = FrameLayout(instrumentation.targetContext)
        val selected = Any()
        val other = Any()
        var eligible = true
        val controller = BotWebFullscreen(root) { it === selected && eligible }
        val rejected = Callback()
        controller.onShowCustomView(other, View(root.context), rejected)
        assertEquals(1, rejected.count)
        val active = Callback()
        val view = View(root.context)
        controller.onShowCustomView(selected, view, active)
        controller.onShowCustomView(selected, view, active)
        val busy = Callback { controller.onHideCustomView(selected) }
        controller.onShowCustomView(selected, View(root.context), busy)
        assertEquals(1, busy.count)
        controller.onHideCustomView(other)
        assertEquals(0, active.count)
        assertEquals(1, root.childCount)
        controller.invalidate(selected)
        assertEquals(1, active.count)
        eligible = false
        val invalid = Callback()
        controller.onShowCustomView(selected, View(root.context), invalid)
        assertEquals(1, invalid.count)
        eligible = true
        val parent = FrameLayout(root.context)
        val parented = View(root.context).also { parent.addView(it) }
        val attached = Callback()
        controller.onShowCustomView(selected, parented, attached)
        assertEquals(1, attached.count)
        assertSame(parent, parented.parent)
        assertEquals(0, root.childCount)
    }

    @Test fun eligibilityFailureIsRejectedWithoutLeavingAnOverlay() = onMain {
        val root = FrameLayout(instrumentation.targetContext)
        val controller = BotWebFullscreen(root) { error("unavailable selection") }
        val callback = Callback()
        controller.onShowCustomView(Any(), View(root.context), callback)
        assertEquals(1, callback.count)
        assertEquals(0, root.childCount)
        assertFalse(controller.onBack())
    }

    @Test fun selectionNavigationPauseAndRecreationHaveExplicitCleanup() = onMain {
        val root = FrameLayout(instrumentation.targetContext)
        val first = Any()
        val second = Any()
        var selected = first
        val controller = BotWebFullscreen(root) { it === selected }
        val a = Callback()
        controller.onShowCustomView(first, View(root.context), a)
        controller.invalidate(first) // page change or selection change, before switching
        selected = second
        val b = Callback()
        controller.onShowCustomView(second, View(root.context), b)
        controller.onHideCustomView(first) // a late callback from the old WebChromeClient
        assertEquals(0, b.count)
        controller.close() // pause / rotation / destroy
        controller.close()
        assertEquals(1, a.count)
        assertEquals(1, b.count)
        assertEquals(0, root.childCount)
        val afterClose = Callback()
        controller.onShowCustomView(second, View(root.context), afterClose)
        assertEquals(1, afterClose.count)
        val recreated = BotWebFullscreen(root) { it === second }
        val c = Callback()
        recreated.onShowCustomView(second, View(root.context), c)
        assertTrue(recreated.onBack())
        assertEquals(1, c.count)
    }

    @Test fun failedAttachmentCompletesAndDetaches() = onMain {
        val root = object : FrameLayout(instrumentation.targetContext) {
            override fun addView(child: View?, params: android.view.ViewGroup.LayoutParams?) {
                throw IllegalStateException("host detached")
            }
        }
        val callback = Callback()
        val view = View(root.context)
        val controller = BotWebFullscreen(root) { true }
        controller.onShowCustomView(Any(), view, callback)
        assertEquals(1, callback.count)
        assertNull(view.parent)
        assertFalse(controller.onBack())
    }
}
