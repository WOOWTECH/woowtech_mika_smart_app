package com.wangzan101.mika.woowbot

import android.os.SystemClock
import android.provider.MediaStore
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.net.InetAddress
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

@RunWith(AndroidJUnit4::class)
class BotWebDownloadFailureDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val server = MockWebServer()
    private val hits = AtomicInteger()
    private lateinit var service: BotService
    private var scenario: ActivityScenario<BotServiceActivity>? = null
    private val name = "synthetic-transfer-failure-4815.bin"

    @Before fun setup() {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = when (request.requestUrl?.encodedPath) {
                "/" -> MockResponse().setHeader("Content-Type", "text/html").setBody("<title>Failure fixture</title><div style='height:120px'>fixture</div><a id='download' href='/download'>download</a>")
                "/download" -> if (hits.incrementAndGet() == 1) MockResponse()
                    .setHeader("Content-Type", "application/octet-stream")
                    .setHeader("Content-Disposition", "attachment; filename=$name").setBody("first webview response")
                    else MockResponse().setResponseCode(500).setBody("synthetic failure")
                else -> MockResponse().setResponseCode(404)
            }
        }
        server.start(InetAddress.getByName("0.0.0.0"), 0)
        // Verify the disposable emulator-local fixture is actually reachable before WebView loads it.
        // This GET only reads the synthetic landing page; it never retries the failing download.
        val readyBy = SystemClock.elapsedRealtime() + 30000
        var ready = false
        while (!ready && SystemClock.elapsedRealtime() < readyBy) {
            ready = runCatching {
                val connection = URL("http://10.0.2.15:${server.port}/").openConnection() as HttpURLConnection
                connection.connectTimeout = 1000; connection.readTimeout = 1000
                try { connection.responseCode == 200 } finally { connection.disconnect() }
            }.getOrDefault(false)
            if (!ready) SystemClock.sleep(250)
        }
        assertTrue("synthetic download fixture is not reachable from the emulator", ready)
        service = BotServices.registry(context).add("Synthetic download failure", "http://10.0.2.15:${server.port}", allowHttpLan = true)
        scenario = ActivityScenario.launch(BotServiceActivity.intent(context, service.id))
    }
    @After fun cleanup() {
        scenario?.close()
        if (::service.isInitialized) runCatching { BotServices.registry(context).remove(service.id) }
        server.shutdown()
    }
    private fun find(view: View): WebView? = when (view) {
        is WebView -> view
        is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { find(view.getChildAt(it)) }
        else -> null
    }
    private fun js(view: WebView, script: String): String? {
        val done = CountDownLatch(1); var result: String? = null
        instrumentation.runOnMainSync { view.evaluateJavascript(script) { result = it; done.countDown() } }
        assertTrue(done.await(15, TimeUnit.SECONDS)); return result
    }
    @Test fun failedDirectTransferShowsFailureAndLeavesNoDownloadedFile() {
        var view: WebView? = null
        val end = SystemClock.elapsedRealtime() + 35000
        while (SystemClock.elapsedRealtime() < end) {
            scenario!!.onActivity { view = find(it.window.decorView) }
            if (view != null && js(view!!, "document.title") == "\"Failure fixture\"") break
            SystemClock.sleep(250)
        }
        val page = requireNotNull(view)
        assertEquals("synthetic fixture page did not load", "\"Failure fixture\"", js(page, "document.title"))
        assertEquals("fixture download link is missing", "true", js(page, "!!document.querySelector('#download')"))
        SystemClock.sleep(6000)
        val xy = IntArray(2)
        instrumentation.runOnMainSync { page.getLocationOnScreen(xy) }
        val now = SystemClock.uptimeMillis()
        instrumentation.uiAutomation.injectInputEvent(MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, xy[0] + 20f, xy[1] + 20f, 0), true)
        instrumentation.uiAutomation.injectInputEvent(MotionEvent.obtain(now, now + 50, MotionEvent.ACTION_UP, xy[0] + 20f, xy[1] + 20f, 0), true)
        js(page, "document.querySelector('#download').click()")
        val failure = context.getString(R.string.bot_services_download_failed)
        compose.waitUntil(30000) { compose.onAllNodesWithText(failure, substring = true).fetchSemanticsNodes().isNotEmpty() }
        assertTrue("native transfer did not receive the failure", hits.get() >= 2)
        context.contentResolver.query(MediaStore.Downloads.EXTERNAL_CONTENT_URI, arrayOf(MediaStore.MediaColumns._ID),
            "${MediaStore.MediaColumns.DISPLAY_NAME} = ?", arrayOf(name), null)!!.use { assertEquals(0, it.count) }
    }
}
