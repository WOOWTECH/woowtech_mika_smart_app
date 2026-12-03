package com.wangzan101.mika.woowbot

import android.os.Bundle
import android.view.View
import android.webkit.WebView
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*

/** A single-variable QA experiment, never a product focus or accessibility workaround. */
internal class AttachedLayoutNavigationFixture(private val waitForLayout: Boolean = true) {
    private var view: WebView? = null
    private var load: (() -> Unit)? = null
    private var pending = false
    private var stopped = false
    private var scheduled = 0
    private var loads = 0
    private var loadedAttached = false
    private var loadedWithSize = false
    private val runnable = Runnable {
        pending = false
        val host = view ?: return@Runnable
        if (!stopped && host.isAttachedToWindow && host.width > 0 && host.height > 0) {
            val action = load ?: return@Runnable
            load = null
            loads++
            loadedAttached = host.isAttachedToWindow
            loadedWithSize = host.width > 0 && host.height > 0
            removeListeners(host)
            action()
        }
    }
    private val attach = object : View.OnAttachStateChangeListener {
        override fun onViewAttachedToWindow(v: View) = maybeSchedule()
        override fun onViewDetachedFromWindow(v: View) = close()
    }
    private val layout = View.OnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> maybeSchedule() }

    fun install() {
        BotServiceActivity.debugInitialNavigationForFixture = { host, action ->
            check(view == null) { "Only one new host belongs to each experiment" }
            view = host
            load = action
            scheduled++
            if (waitForLayout) {
                host.addOnAttachStateChangeListener(attach)
                host.addOnLayoutChangeListener(layout)
                maybeSchedule()
            } else {
                // Matched baseline: invoke the same guarded host callback immediately.
                load = null
                loads++
                loadedAttached = host.isAttachedToWindow
                loadedWithSize = host.width > 0 && host.height > 0
                action()
            }
        }
    }

    private fun maybeSchedule() {
        val host = view ?: return
        if (!stopped && !pending && load != null && host.isAttachedToWindow && host.width > 0 && host.height > 0) {
            pending = true
            host.post(runnable)
        }
    }

    fun assertLoadedOnce() {
        val inst = InstrumentationRegistry.getInstrumentation()
        inst.runOnMainSync {
            inst.sendStatus(2, Bundle().apply {
                putInt("attached_navigation_scheduled", scheduled)
                putInt("attached_navigation_loads", loads)
                putBoolean("navigation_wait_for_layout", waitForLayout)
                putBoolean("loaded_attached", loadedAttached)
                putBoolean("loaded_with_size", loadedWithSize)
            })
            assertEquals("experiment hook must execute once", 1, scheduled)
            assertEquals("initial navigation must execute once", 1, loads)
            if (waitForLayout) {
                assertTrue("initial navigation ran before attach", loadedAttached)
                assertTrue("initial navigation ran before layout", loadedWithSize)
            }
        }
    }

    private fun removeListeners(host: WebView) {
        host.removeOnAttachStateChangeListener(attach)
        host.removeOnLayoutChangeListener(layout)
        host.removeCallbacks(runnable)
    }

    /** Main thread only, called before ActivityScenario cleanup even after failed setup. */
    fun close() {
        stopped = true
        load = null
        view?.let(::removeListeners)
        view = null
        pending = false
    }
}
