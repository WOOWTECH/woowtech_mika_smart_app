package com.wangzan101.mika.woowbot

import android.graphics.Rect
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.webkit.WebResourceResponse
import android.webkit.WebView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import org.json.JSONTokener
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayInputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Product website host, real WebView, and a disposable local document; no live website. */
@RunWith(AndroidJUnit4::class)
class BotWebImeAccessibilityDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val services = mutableListOf<BotService>()
    private var scenario: ActivityScenario<BotServiceActivity>? = null
    private val page = """<!doctype html><html lang="zh-Hant"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1"><title>輸入測試</title></head><body>
        <label for="composer">訊息輸入</label><textarea id="composer" rows="3"></textarea>
        <div id="editor" role="textbox" contenteditable="true" aria-label="富文字輸入" style="min-height:48px;border:1px solid black"></div>
        <button id="send" disabled>傳送訊息</button><div id="status" role="status" aria-live="polite">尚未傳送</div>
        <script>
        window.events=[]; window.focusTrace=[]; const composer=document.querySelector('#composer');
        for (const type of ['pointerdown','click','focusin','focusout'])
          document.addEventListener(type, e => window.focusTrace.push({type:type,id:e.target.id || e.target.tagName}), true);
        for (const element of [composer, document.querySelector('#editor')]) {
          for (const type of ['compositionstart','compositionupdate','compositionend','input'])
            element.addEventListener(type, e => { window.events.push({id:element.id,type:type,composing:!!e.isComposing});
              document.querySelector('#send').disabled = !composer.value; });
        }
        document.querySelector('#send').addEventListener('click', () => {
          document.querySelector('#status').textContent='已傳送：'+composer.value;
        });
        </script></body></html>""".trimIndent()

    @Before fun setUp() {
        // Connect UiAutomation before WebView creation so Chromium enables its accessibility tree.
        instrumentation.uiAutomation
        var supported = false
        instrumentation.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue("MULTI_PROFILE is required", supported)
        BotServiceActivity.debugWebFixture = { WebResourceResponse("text/html", "UTF-8", ByteArrayInputStream(page.toByteArray(Charsets.UTF_8))) }
        services += BotServices.registry(context).add("IME fixture", "https://web-entry-fixture.invalid")
        scenario = ActivityScenario.launch(BotServiceActivity.intent(context, services.single().id))
        waitFor("website did not load") { web()?.let { jsString(it, "document.title") == "輸入測試" } == true }
        // Editable virtual nodes can appear behind the host's startup overlay. The native
        // switch button is only composed after the fixture has actually been revealed.
        val switchLabel = context.getString(R.string.bot_services_switch)
        waitFor("host did not reveal the website") {
            node(switchLabel)?.isVisibleToUser == true && webReady()
        }
    }

    @After fun tearDown() {
        scenario?.close()
        BotServiceActivity.debugWebFixture = null
        services.forEach { runCatching { BotServices.registry(context).remove(it.id) } }
    }

    private fun waitFor(message: String, condition: () -> Boolean) {
        val deadline = SystemClock.elapsedRealtime() + 35_000
        while (SystemClock.elapsedRealtime() < deadline) {
            if (condition()) return
            SystemClock.sleep(200)
        }
        throw AssertionError(message)
    }

    private fun findWeb(view: View): WebView? = when (view) {
        is WebView -> view
        is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { findWeb(view.getChildAt(it)) }
        else -> null
    }
    private fun web(): WebView? {
        var result: WebView? = null
        scenario?.onActivity { result = findWeb(it.window.decorView) }
        return result
    }
    private fun webReady(): Boolean {
        var ready = false
        scenario?.onActivity { activity ->
            val view = findWeb(activity.window.decorView)
            ready = view != null && view.isAttachedToWindow && view.isShown && view.hasWindowFocus() &&
                view.width > 0 && view.height > 0
        }
        return ready
    }
    private fun js(view: WebView, script: String): String? {
        val done = CountDownLatch(1)
        var result: String? = null
        instrumentation.runOnMainSync { view.evaluateJavascript(script) { result = it; done.countDown() } }
        assertTrue("JavaScript callback timed out", done.await(15, TimeUnit.SECONDS))
        return result
    }
    private fun jsString(view: WebView, script: String): String? =
        js(view, script)?.let { JSONTokener(it).nextValue() as? String }
    private fun findNode(root: AccessibilityNodeInfo?, label: String, editable: Boolean): AccessibilityNodeInfo? {
        if (root == null) return null
        if ((!editable || root.isEditable) && (root.text?.toString() == label || root.contentDescription?.toString() == label || root.hintText?.toString() == label)) return root
        for (i in 0 until root.childCount) findNode(root.getChild(i), label, editable)?.let { return it }
        return null
    }
    private fun node(label: String, editable: Boolean = false) = findNode(instrumentation.uiAutomation.rootInActiveWindow, label, editable)

    private fun focusDiagnostics(view: WebView, label: String): String {
        var nativeState = "unavailable"
        instrumentation.runOnMainSync {
            val visible = Rect()
            val globalVisible = view.getGlobalVisibleRect(visible)
            nativeState = "attached=${view.isAttachedToWindow},shown=${view.isShown}," +
                "windowFocus=${view.hasWindowFocus()},viewFocus=${view.hasFocus()}," +
                "visible=$globalVisible:$visible,size=${view.width}x${view.height}"
        }
        val field = node(label, editable = true)
        val bounds = Rect()
        field?.getBoundsInScreen(bounds)
        val nodeState = "present=${field != null},visible=${field?.isVisibleToUser}," +
            "focused=${field?.isFocused},clickable=${field?.isClickable},bounds=$bounds,actions=${field?.actionList}"
        val dom = js(view, "JSON.stringify({active:document.activeElement && (document.activeElement.id || document.activeElement.tagName)," +
            "hasFocus:document.hasFocus(),visibility:document.visibilityState,trace:window.focusTrace})")
        return "native=[$nativeState], node=[$nodeState], dom=$dom"
    }

    private fun focusAndConnect(label: String, id: String): Pair<WebView, InputConnection> {
        waitFor("visible editable node $label or focused host window missing") {
            webReady() && node(label, editable = true)?.isVisibleToUser == true
        }
        val view = web()!!
        val accepted = node(label, editable = true)!!.performAction(AccessibilityNodeInfo.ACTION_CLICK)
        if (!accepted) throw AssertionError("accessibility click failed for $label; ${focusDiagnostics(view, label)}")
        val deadline = SystemClock.elapsedRealtime() + 35_000
        while (SystemClock.elapsedRealtime() < deadline && jsString(view, "document.activeElement.id") != id) {
            SystemClock.sleep(200)
        }
        if (jsString(view, "document.activeElement.id") != id) {
            throw AssertionError("$id did not receive focus; ${focusDiagnostics(view, label)}")
        }
        var connection: InputConnection? = null
        waitFor("no WebView input connection for $id") {
            instrumentation.runOnMainSync { connection = view.onCreateInputConnection(EditorInfo()) }
            connection != null
        }
        return view to connection!!
    }
    private fun ime(action: () -> Boolean) {
        var accepted = false
        instrumentation.runOnMainSync { accepted = action() }
        assertTrue("WebView rejected IME operation", accepted)
    }
    private fun composeChinese(connection: InputConnection) {
        ime { connection.setComposingText("ㄋ", 1) }
        ime { connection.setComposingText("你好", 1) }
        ime { connection.commitText("你好", 1) }
        ime { connection.finishComposingText() }
    }
    private fun assertComposition(view: WebView, id: String) {
        waitFor("composition and input events missing for $id") {
            js(view, "(()=>{const e=window.events.filter(e=>e.id==='$id').map(e=>e.type);const start=e.indexOf('compositionstart');return start>=0 && e.indexOf('compositionend',start+1)>start && e.includes('input')})()") == "true"
        }
    }

    @Test fun chineseCompositionAndReplacementReachTextarea() {
        val (view, connection) = focusAndConnect("訊息輸入", "composer")
        composeChinese(connection)
        waitFor("committed Chinese text missing") { jsString(view, "document.querySelector('#composer').value") == "你好" }
        assertComposition(view, "composer")
        ime { connection.setSelection(0, 2) }
        ime { connection.commitText("繁體中文🙂", 1) }
        waitFor("replacement or supplementary character lost") { jsString(view, "document.querySelector('#composer').value") == "繁體中文🙂" }
        assertEquals("false", js(view, "document.querySelector('#send').disabled"))
    }

    @Test fun chineseCompositionReachesContentEditable() {
        val (view, connection) = focusAndConnect("富文字輸入", "editor")
        composeChinese(connection)
        waitFor("contenteditable lost committed text") { jsString(view, "document.querySelector('#editor').textContent") == "你好" }
        assertComposition(view, "editor")
    }

    @Test fun accessibleControlsExposeStateAndCanSubmitChineseText() {
        val (view, connection) = focusAndConnect("訊息輸入", "composer")
        waitFor("send button missing or unexpectedly enabled") { node("傳送訊息")?.let { !it.isEnabled } == true }
        ime { connection.commitText("無障礙測試", 1) }
        waitFor("send button was not exposed as enabled") { node("傳送訊息")?.let { it.isEnabled && it.isClickable } == true }
        assertTrue("accessibility button click failed", node("傳送訊息")!!.performAction(AccessibilityNodeInfo.ACTION_CLICK))
        waitFor("accessible submit did not reach the website") { jsString(view, "document.querySelector('#status').textContent") == "已傳送：無障礙測試" }
        waitFor("updated status missing from accessibility tree") { node("已傳送：無障礙測試") != null }
    }
}
