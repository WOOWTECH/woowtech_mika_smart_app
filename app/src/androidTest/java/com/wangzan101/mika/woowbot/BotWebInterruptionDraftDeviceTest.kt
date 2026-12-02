package com.wangzan101.mika.woowbot

import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.webkit.WebResourceResponse
import android.webkit.WebView
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayInputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Activity lifecycle simulation only; this does not simulate or verify a phone call. */
@RunWith(AndroidJUnit4::class)
class BotWebInterruptionDraftDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val origin = "https://web-entry-fixture.invalid"
    private lateinit var service: BotService
    private var scenario: ActivityScenario<BotServiceActivity>? = null
    private val page = """<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Interruption draft fixture</title><form id="form"><textarea id="draft"></textarea>
        <button type="submit">Send</button></form><script>
        window.pageMarker = Math.random().toString();
        window.inputEvents = 0; window.submissions = 0;
        document.querySelector('#draft').addEventListener('input', () => window.inputEvents++);
        document.querySelector('#form').addEventListener('submit', e => { e.preventDefault(); window.submissions++; });
        </script>""".trimIndent()

    @Before fun setup() {
        var supported = false
        instrumentation.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue("MULTI_PROFILE required", supported)
        BotServiceActivity.debugWebFixture = { WebResourceResponse("text/html", "UTF-8", ByteArrayInputStream(page.toByteArray())) }
        service = BotServices.registry(context).add("Interruption draft fixture", origin)
        scenario = ActivityScenario.launch(BotServiceActivity.intent(context, service.id))
    }

    @After fun cleanup() {
        scenario?.close()
        BotServiceActivity.debugWebFixture = null
        if (::service.isInitialized) BotServices.registry(context).remove(service.id)
    }

    private fun findWeb(view: View): WebView? = when (view) {
        is WebView -> view
        is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { findWeb(view.getChildAt(it)) }
        else -> null
    }

    private fun web(): WebView? {
        var found: WebView? = null
        scenario!!.onActivity { found = findWeb(it.window.decorView) }
        return found
    }

    private fun js(view: WebView, script: String): String? {
        val done = CountDownLatch(1)
        var result: String? = null
        instrumentation.runOnMainSync { view.evaluateJavascript(script) { result = it; done.countDown() } }
        assertTrue("JavaScript timed out", done.await(15, TimeUnit.SECONDS))
        return result
    }

    private fun awaitWeb(): WebView {
        val end = SystemClock.elapsedRealtime() + 35000
        while (SystemClock.elapsedRealtime() < end) {
            val view = web()
            if (view != null && js(view, "document.title") == "\"Interruption draft fixture\"") return view
            SystemClock.sleep(200)
        }
        throw AssertionError("synthetic website did not load")
    }

    private fun assertDraftSurvives(vararg states: Lifecycle.State) {
        val original = awaitWeb()
        val marker = js(original, "window.pageMarker")
        assertNotNull(marker)
        assertEquals("true", js(original, "!document.querySelector('#draft').disabled && !document.querySelector('#draft').readOnly"))
        // DOM input events model edits without claiming to test the keyboard or IME.
        js(original, "document.querySelector('#draft').value='unsaved draft 4815'; document.querySelector('#draft').dispatchEvent(new Event('input', {bubbles:true}));")
        assertEquals("\"unsaved draft 4815\"", js(original, "document.querySelector('#draft').value"))
        assertEquals("1", js(original, "window.inputEvents"))
        assertEquals("0", js(original, "window.submissions"))

        for (state in states) {
            scenario!!.moveToState(state)
            assertEquals("activity did not reach interrupted state", state, scenario!!.state)
            scenario!!.moveToState(Lifecycle.State.RESUMED)
            assertEquals(Lifecycle.State.RESUMED, scenario!!.state)
            val resumed = awaitWeb()
            assertSame("WebView replaced during lifecycle transition", original, resumed)
            assertEquals("page was reloaded", marker, js(resumed, "window.pageMarker"))
            assertEquals("true", js(resumed, "!document.querySelector('#draft').disabled && !document.querySelector('#draft').readOnly"))
            assertEquals("\"unsaved draft 4815\"", js(resumed, "document.querySelector('#draft').value"))
            assertEquals("1", js(resumed, "window.inputEvents"))
            assertEquals("0", js(resumed, "window.submissions"))
        }
        js(original, "document.querySelector('#draft').value+=' continued'; document.querySelector('#draft').dispatchEvent(new Event('input', {bubbles:true}));")
        assertEquals("\"unsaved draft 4815 continued\"", js(original, "document.querySelector('#draft').value"))
        assertEquals("2", js(original, "window.inputEvents"))
        assertEquals("0", js(original, "window.submissions"))
    }

    @Test fun pausedActivityResumesWithUnsavedDraft() = assertDraftSurvives(Lifecycle.State.STARTED, Lifecycle.State.STARTED)

    @Test fun stoppedActivityResumesWithUnsavedDraft() = assertDraftSurvives(Lifecycle.State.CREATED)
}
