package com.wangzan101.mika.woowbot

import android.content.ComponentName
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.ResultReceiver
import android.os.Bundle
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONObject
import org.junit.After
import org.junit.AfterClass
import org.junit.Assert.*
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Test
import org.junit.runner.RunWith
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/** Real service mode, pure framework WebView, native InputConnection, strict ACTION_CLICK. */
@RunWith(AndroidJUnit4::class)
class BotWebRealServiceVanillaDeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    // The repeat wrapper supplies its own class binding; it does not run this class's hooks.
    internal var readerBinding = classBinding
    private val service get() = readerBinding.service
    private val nonce = UUID.randomUUID().toString()
    private var sequence = 0
    private var launched = false
    private val closeRequestId = UUID.randomUUID().toString()
    private var instance: String? = null
    private val closed = CountDownLatch(1)
    private val closeReplyCount = AtomicInteger()
    private val closeReply = AtomicReference<Bundle?>()
    private val onClosed = object : ResultReceiver(Handler(Looper.getMainLooper())) {
        override fun onReceiveResult(resultCode: Int, resultData: Bundle?) {
            closeReplyCount.incrementAndGet()
            // Keep the first reply, including an unexpected destruction. A later valid
            // close must not overwrite a configuration-change/early-destruction failure.
            closeReply.compareAndSet(null, (resultData ?: Bundle()).apply { putInt("resultCode", resultCode) })
            closed.countDown()
        }
    }

    @Before fun setUp() {
        readerBinding.beforeMethod()
        inst.context.startActivity(Intent().setClassName(inst.context.packageName, ReaderLikeWebViewControlActivity::class.java.name)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK).putExtra("nonce", nonce).putExtra("closedReply", onClosed))
        launched = true
        await("vanilla fixture not ready", 35_000) {
            it.optString("nonce") == nonce && it.optBoolean("windowFocus") && it.optJSONObject("dom")?.optBoolean("ready") == true
        }
        val ready = snapshot()
        instance = ready.getString("instance")
        assertEquals("control must be plain WebView", "android.webkit.WebView", ready.getString("webViewClass"))
        assertServiceVisibleInVanilla(ready)
        service.assertVisible("vanilla-ready")
    }

    @After fun tearDown() {
        readerBinding.afterMethod(
            "vanilla process service visibility" to {
                if (launched) assertServiceVisibleInVanilla(snapshot())
            },
            "close vanilla activity" to {
                if (launched) {
                    check(Looper.myLooper() != Looper.getMainLooper()) { "Never wait for destruction on main" }
                    inst.context.sendBroadcast(Intent(ReaderLikeWebViewControlActivity.COMMAND)
                        .setPackage(inst.context.packageName).putExtra("nonce", nonce).putExtra("operation", "close")
                        .putExtra("instance", instance ?: snapshot().optString("instance"))
                        .putExtra("closeRequestId", closeRequestId))
                    assertTrue("vanilla onDestroy acknowledgement missing", closed.await(15, TimeUnit.SECONDS))
                    val reply = closeReply.get()
                    assertEquals("vanilla destruction reply must match this host", nonce, reply?.getString("nonce"))
                    assertEquals("destruction was not requested by this close", closeRequestId, reply?.getString("closeRequestId"))
                    if (instance != null) assertEquals("destruction belongs to an older Activity instance", instance, reply?.getString("instance"))
                    assertEquals("vanilla destruction reported a cleanup failure", 0, reply?.getInt("resultCode"))
                    for (step in listOf("callbacksRemoved", "receiverRemoved", "viewDetached", "webDestroyed", "superDestroyed")) {
                        assertTrue("vanilla cleanup did not complete: $step", reply?.getBoolean(step) == true)
                    }
                    assertEquals("vanilla destruction reply duplicated", 1, closeReplyCount.get())
                    inst.sendStatus(2, Bundle().apply { putBoolean("vanilla_destroy_acknowledged", true) })
                }
            }
        )
    }

    companion object {
        private val classBinding = ReaderLikeClassBinding("vanilla")
        @BeforeClass @JvmStatic fun bindReaderForClass() = classBinding.setUp()
        @AfterClass @JvmStatic fun restoreReaderAfterClass() = classBinding.tearDown()
    }

    private fun find(root: AccessibilityNodeInfo?, predicate: (AccessibilityNodeInfo) -> Boolean): AccessibilityNodeInfo? {
        if (root == null) return null
        if (predicate(root)) return root
        for (i in 0 until root.childCount) find(root.getChild(i), predicate)?.let { return it }
        return null
    }
    private fun node(label: String, editable: Boolean = false) = find(service.automation.rootInActiveWindow) {
        (!editable || it.isEditable) &&
            (it.text?.toString() == label || it.contentDescription?.toString() == label || it.hintText?.toString() == label)
    }
    private fun snapshot(): JSONObject {
        val prefix = ReaderLikeWebViewControlActivity.PROBE
        val n = find(service.automation.rootInActiveWindow) { it.text?.startsWith(prefix) == true }
        return n?.text?.toString()?.removePrefix(prefix)?.let { JSONObject(it) } ?: JSONObject()
    }
    private fun report(phase: String, observation: JSONObject = snapshot()) {
        inst.sendStatus(2, Bundle().apply {
            putString("real_service_vanilla_observation", JSONObject().put("phase", phase).put("state", observation).toString())
        })
    }
    private fun await(message: String, timeout: Long = 10_000, condition: (JSONObject) -> Boolean): JSONObject {
        val until = SystemClock.elapsedRealtime() + timeout
        var state = snapshot()
        while (SystemClock.elapsedRealtime() < until && !condition(state)) {
            SystemClock.sleep(150)
            state = snapshot()
        }
        report(message, state)
        val passed = condition(state)
        if (!passed) {
            val diagnostics = runCatching { WebFocusTreeDiagnostics.afterFailure(service.automation) }.getOrElse { it.toString() }
            report("failed-query-tree", JSONObject().put("message", message).put("tree", diagnostics))
        }
        assertTrue("$message: $state", passed)
        return state
    }
    private fun assertServiceVisibleInVanilla(state: JSONObject) {
        val services = state.optJSONArray("enabledServicesVisibleToApp")
        assertTrue("vanilla process cannot see OS-bound test service: $state", state.optBoolean("managerEnabled") &&
            services != null && (0 until services.length()).any {
                ComponentName.unflattenFromString(services.getJSONObject(it).optString("id")) == service.component
            })
    }
    private fun eventCount(state: JSONObject, list: String, id: String, type: String): Int {
        val events = state.getJSONObject("dom").getJSONArray(list)
        return (0 until events.length()).count { events.getJSONObject(it).optString("id") == id && events.getJSONObject(it).optString("type") == type }
    }
    private fun focus(label: String, id: String) {
        await("visible editable missing") { node(label, true)?.isVisibleToUser == true }
        val before = snapshot()
        assertNotEquals("target already focused", id, before.getJSONObject("dom").getString("active"))
        assertEquals("fixture already has focus events", 0, before.getJSONObject("dom").getJSONArray("trace").length())
        assertTrue("vanilla ACTION_CLICK rejected: $before", node(label, true)!!.performAction(AccessibilityNodeInfo.ACTION_CLICK))
        val after = await("vanilla ACTION_CLICK did not focus $id") {
            it.optJSONObject("dom")?.optString("active") == id && eventCount(it, "trace", id, "focusin") == 1
        }
        assertServiceVisibleInVanilla(after)
    }
    private fun send(operation: String, text: String? = null) {
        inst.context.sendBroadcast(Intent(ReaderLikeWebViewControlActivity.COMMAND).setPackage(inst.context.packageName)
            .putExtra("nonce", nonce).putExtra("sequence", ++sequence).putExtra("operation", operation).putExtra("text", text))
    }
    private fun ime(operation: String, text: String? = null) {
        send(operation, text)
        val result = await("native InputConnection $operation receipt missing") { it.optInt("sequence") == sequence }
        assertTrue("native InputConnection rejected $operation: $result", result.optBoolean("accepted"))
        assertEquals("native InputConnection error", "", result.optString("error"))
    }
    private fun compose(label: String, id: String) {
        focus(label, id)
        ime("compose", "ㄋ")
        await("initial composition missing") { it.optJSONObject("dom")?.optString(id) == "ㄋ" }
        ime("compose", "你好")
        ime("commit", "你好")
        ime("finish")
        val state = await("Chinese commit or composition events missing") {
            it.optJSONObject("dom")?.optString(id) == "你好" && eventCount(it, "events", id, "compositionend") == 1
        }
        assertEquals("composition must start once", 1, eventCount(state, "events", id, "compositionstart"))
        assertTrue("input event missing", eventCount(state, "events", id, "input") > 0)
        assertEquals("composition must not submit", 0, state.getJSONObject("dom").getInt("submitCount"))
        assertEquals("composition lost focus", id, state.getJSONObject("dom").getString("active"))
    }
    private fun clickButton(label: String, id: String, counter: String) {
        await("button $label must expose enabled/clickable") { node(label)?.let { n -> n.isVisibleToUser && n.isEnabled && n.isClickable } == true }
        val button = node(label)!!
        assertFalse("button must be noneditable", button.isEditable)
        assertEquals("button already activated", 0, snapshot().getJSONObject("dom").getInt(counter))
        assertTrue("button ACTION_CLICK rejected", button.performAction(AccessibilityNodeInfo.ACTION_CLICK))
        await("button ACTION_CLICK did not reach DOM") { it.optJSONObject("dom")?.optInt(counter) == 1 }
        SystemClock.sleep(750)
        val after = snapshot()
        report("button-after-settle", after)
        assertEquals("button activation duplicated", 1, after.getJSONObject("dom").getInt(counter))
        assertEquals("button must dispatch exactly one DOM click", 1, eventCount(after, "trace", id, "click"))
    }

    /** Independent raw-platform controls; never use a product subclass or activation fallback. */
    internal fun repeatedActivation(label: String, id: String, reopenIme: Boolean) {
        focus(label, id)
        if (reopenIme) {
            await("initial IME must actually be visible") { it.optBoolean("imeVisible") }
            send("hideIme")
            // hideSoftInput's return is not a visibility result. Assert the real window instead.
            val hidden = await("IME must hide without blur") {
                it.optInt("sequence") == sequence && !it.optBoolean("imeVisible") &&
                    it.optJSONObject("dom")?.optString("active") == id
            }
            assertEquals("native hide error", "", hidden.optString("error"))
            assertEquals("hiding IME blurred field", 0, eventCount(hidden, "trace", id, "focusout"))
        }
        ime("compose", "ㄋ")
        await("composition not ready before repeat click") {
            it.optJSONObject("dom")?.optString(id) == "ㄋ" &&
                eventCount(it, "events", id, "compositionstart") == 1 && node(label, true)?.isFocused == true
        }
        val before = snapshot()
        assertEquals("composition already ended", 0, eventCount(before, "events", id, "compositionend"))
        assertEquals("field already blurred", 0, eventCount(before, "trace", id, "focusout"))
        if (reopenIme) assertFalse("composing unexpectedly reopened IME", before.getBoolean("imeVisible"))
        report("before-repeated-action-click", before)
        assertTrue("repeated vanilla ACTION_CLICK rejected", node(label, true)!!.performAction(AccessibilityNodeInfo.ACTION_CLICK))
        if (reopenIme) await("same-field ACTION_CLICK must reopen actual IME") { it.optBoolean("imeVisible") }
        SystemClock.sleep(750)
        val after = snapshot()
        report("after-repeated-action-click", after)
        assertEquals("repeat click lost focus", id, after.getJSONObject("dom").getString("active"))
        assertEquals("repeat click lost composing text", "ㄋ", after.getJSONObject("dom").getString(id))
        assertEquals("repeat click ended composition", 0, eventCount(after, "events", id, "compositionend"))
        assertEquals("repeat click restarted composition", 1, eventCount(after, "events", id, "compositionstart"))
        assertEquals("repeat click blurred field", 0, eventCount(after, "trace", id, "focusout"))
        assertEquals("repeat click refocused field", 1, eventCount(after, "trace", id, "focusin"))
        ime("compose", "你好")
        ime("commit", "你好")
        ime("finish")
        val committed = await("repeat activation Chinese commit missing") {
            it.optJSONObject("dom")?.optString(id) == "你好" && eventCount(it, "events", id, "compositionend") == 1
        }
        assertEquals("composition must start once", 1, eventCount(committed, "events", id, "compositionstart"))
        assertEquals("composition must not submit", 0, committed.getJSONObject("dom").getInt("submitCount"))
        assertEquals("composition lost focus", id, committed.getJSONObject("dom").getString("active"))
        assertServiceVisibleInVanilla(committed)
    }
    @Test fun vanillaTextareaActionClick() = focus("訊息輸入", "composer")
    @Test fun vanillaEditorActionClick() = focus("富文字輸入", "editor")
    @Test fun vanillaTextareaChineseComposition() = compose("訊息輸入", "composer")
    @Test fun vanillaEditorChineseComposition() = compose("富文字輸入", "editor")
    @Test fun vanillaNonEditableButtonActionClick() = clickButton("控制按鈕", "plainButton", "buttonCount")
    @Test fun vanillaChineseSubmitActionClickExactlyOnce() {
        focus("訊息輸入", "composer")
        await("send button must initially expose disabled") { node("傳送訊息")?.isEnabled == false }
        ime("commit", "無障礙測試")
        await("send button DOM state missing") { it.optJSONObject("dom")?.optBoolean("sendDisabled", true) == false }
        clickButton("傳送訊息", "send", "submitCount")
        val after = snapshot()
        assertEquals("wrong submitted Chinese", "已傳送：無障礙測試", after.getJSONObject("dom").getString("status"))
        await("submitted status missing from AX tree") { node("已傳送：無障礙測試") != null }
    }
}
