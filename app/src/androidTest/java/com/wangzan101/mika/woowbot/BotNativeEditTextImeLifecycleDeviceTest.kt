package com.wangzan101.mika.woowbot

import android.content.ComponentName
import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.UUID

/** Independent lifecycle diagnosis, not a substitute for product ACTION_CLICK acceptance. */
@RunWith(AndroidJUnit4::class)
class BotNativeEditTextImeLifecycleDeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val service = ReaderLikeServiceFixture()
    private val nonce = UUID.randomUUID().toString()
    private var sequence = 0
    private var launched = false

    @Before fun setUp() {
        service.setUp()
        inst.context.startActivity(Intent().setClassName(inst.context.packageName,
            ReaderLikeNativeEditTextControlActivity::class.java.name)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK).putExtra("nonce", nonce))
        launched = true
        val ready = await("native activity ready", 15_000) {
            it.optString("nonce") == nonce && it.optBoolean("windowFocus") && field()?.isVisibleToUser == true
        }
        assertLatinIme(ready)
        service.assertVisible("native-edittext-ready")
        assertEquals("fresh native draft", "", ready.getString("text"))
        assertFalse("field must start unfocused", ready.getBoolean("viewFocus"))
    }

    @After fun tearDown() {
        try {
            if (launched) {
                try {
                    val final = snapshot()
                    report("final-including-failure", final)
                    assertLatinIme(final)
                    assertEquals("trace overflow is incomplete evidence", 0, final.getInt("traceDropped"))
                } finally {
                    send("close")
                    val until = SystemClock.elapsedRealtime() + 10_000
                    while (SystemClock.elapsedRealtime() < until && snapshot().optString("nonce") == nonce) SystemClock.sleep(100)
                    assertNotEquals("native activity did not close", nonce, snapshot().optString("nonce"))
                }
            }
        } finally { service.tearDown() }
    }

    private fun find(node: AccessibilityNodeInfo?, predicate: (AccessibilityNodeInfo) -> Boolean): AccessibilityNodeInfo? {
        if (node == null) return null
        if (predicate(node)) return node
        for (i in 0 until node.childCount) find(node.getChild(i), predicate)?.let { return it }
        return null
    }
    private fun field() = find(service.automation.rootInActiveWindow) {
        it.isEditable && it.contentDescription?.toString() == ReaderLikeNativeEditTextControlActivity.LABEL
    }
    private fun snapshot(): JSONObject {
        val prefix = ReaderLikeNativeEditTextControlActivity.PROBE
        val node = find(service.automation.rootInActiveWindow) { it.text?.startsWith(prefix) == true }
        return node?.text?.toString()?.removePrefix(prefix)?.let(::JSONObject) ?: JSONObject()
    }
    private fun report(phase: String, state: JSONObject = snapshot()) {
        inst.sendStatus(2, Bundle().apply {
            putString("native_edittext_ime_observation", JSONObject().put("phase", phase).put("state", state).toString())
        })
    }
    private fun await(message: String, timeout: Long = 10_000, predicate: (JSONObject) -> Boolean): JSONObject {
        val until = SystemClock.elapsedRealtime() + timeout
        var state = snapshot()
        while (SystemClock.elapsedRealtime() < until && !predicate(state)) {
            SystemClock.sleep(100); state = snapshot()
        }
        report(message, state)
        assertTrue("$message: $state", predicate(state))
        return state
    }
    private fun assertLatinIme(state: JSONObject) {
        assertEquals("must retain actual AOSP LatinIME, not a replacement test IME",
            ComponentName("com.android.inputmethod.latin", "com.android.inputmethod.latin.LatinIME"),
            ComponentName.unflattenFromString(state.optString("defaultIme")))
    }
    private fun send(operation: String, text: String? = null) {
        inst.context.sendBroadcast(Intent(ReaderLikeNativeEditTextControlActivity.COMMAND)
            .setPackage(inst.context.packageName).putExtra("nonce", nonce).putExtra("sequence", ++sequence)
            .putExtra("operation", operation).putExtra("text", text))
    }
    private fun command(operation: String, text: String? = null, requireAccepted: Boolean = true): JSONObject {
        send(operation, text)
        val result = await("command $operation receipt") { it.optInt("sequence") == sequence }
        assertEquals("native command error", "", result.getString("error"))
        if (requireAccepted) assertTrue("native command rejected: $result", result.getBoolean("accepted"))
        return result
    }
    private fun focusAndCapture() {
        assertTrue("initial native ACTION_CLICK rejected", field()!!.performAction(AccessibilityNodeInfo.ACTION_CLICK))
        await("native field focused") { it.optBoolean("viewFocus") && it.optBoolean("windowFocus") }
        command("captureExternal") // Deliberately retained through hide/show, as in the original WebView diagnostic.
        await("initial actual IME visible") { it.optBoolean("imeVisible") }
    }
    private fun hide() {
        command("hide", requireAccepted = false) // Only real WindowInsets proves hide completed.
        await("hidden without losing input focus") {
            !it.optBoolean("imeVisible") && it.optBoolean("viewFocus") && it.optBoolean("windowFocus")
        }
    }
    private fun show(): JSONObject {
        command("show") // Native control only; never used to replace a product AX_CLICK assertion.
        await("native actual IME visible again") { it.optBoolean("imeVisible") }
        SystemClock.sleep(750)
        return command("checkpoint")
    }
    private fun failuresAcrossShow(before: JSONObject, after: JSONObject): MutableList<String> {
        val errors = mutableListOf<String>()
        if (!after.getBoolean("viewFocus") || !after.getBoolean("windowFocus")) errors += "lost focus"
        if (!after.getBoolean("imeVisible")) errors += "actual IME not visible"
        if (before.getInt("externalConnectionId") != after.getInt("externalConnectionId")) errors += "external IC replaced by fixture"
        if (after.getInt("traceDropped") != 0) errors += "trace overflow"
        val trace = after.getJSONArray("trace")
        for (i in before.getJSONArray("trace").length() until trace.length()) {
            val event = trace.getJSONObject(i)
            if (event.optString("kind") == "viewFocus" && event.optString("detail") == "false") errors += "blur during show"
        }
        return errors
    }

    @Test fun hiddenExternalCompositionSurvivesNativeImeReopen() {
        focusAndCapture()
        hide()
        command("compose", "ㄋ")
        val before = command("checkpoint")
        // Require a live composing span at the exact pre-show boundary; text alone cannot prove composition.
        assertEquals("hidden composition text", "ㄋ", before.getString("text"))
        assertFalse("external composition reopened IME", before.getBoolean("imeVisible"))
        assertEquals("composition already ended before show: $before", 0, before.getInt("composingStart"))
        assertEquals("composition already ended before show: $before", 1, before.getInt("composingEnd"))
        report("negative-before-show", before)
        val after = show()
        report("negative-after-show", after)
        val errors = failuresAcrossShow(before, after)
        if (after.getString("text") != "ㄋ") errors += "show changed composing text"
        if (after.getInt("composingStart") != 0 || after.getInt("composingEnd") != 1) errors += "show ended or moved composing span"
        val trace = after.getJSONArray("trace")
        for (i in before.getJSONArray("trace").length() until trace.length()) {
            val event = trace.getJSONObject(i)
            if (event.optString("kind") == "finishComposingText.before") errors += "finishComposingText during show on IC ${event.optInt("connection")}, origin=${event.optString("origin")}"
            if (event.optString("kind") == "composingSpans" && event.optString("detail") == "-1:-1") errors += "composing span removed during show"
        }
        // Complete the same replacement/commit sequence even when preservation failed, retaining duplication evidence.
        command("compose", "你好")
        command("commit", "你好")
        command("finish")
        SystemClock.sleep(750)
        val committed = command("checkpoint")
        report("negative-final-commit", committed)
        if (committed.getString("text") != "你好") errors += "commit not exact: ${committed.getString("text")}"
        if (committed.getInt("composingStart") != -1 || committed.getInt("composingEnd") != -1) errors += "commit left composing span"
        assertTrue("Strict native hidden-composition failures: $errors; before=$before; after=$after; committed=$committed", errors.isEmpty())
    }

    @Test fun committedDraftSurvivesNativeImeReopen() {
        focusAndCapture()
        command("commit", "草稿")
        command("finish")
        hide()
        val before = command("checkpoint")
        assertEquals("committed draft before show", "草稿", before.getString("text"))
        assertEquals("committed draft must have no composing span", -1, before.getInt("composingStart"))
        assertEquals("committed draft must have no composing span", -1, before.getInt("composingEnd"))
        report("positive-before-show", before)
        val after = show()
        report("positive-after-show", after)
        val errors = failuresAcrossShow(before, after)
        if (after.getString("text") != "草稿") errors += "show changed committed draft"
        if (after.getInt("selectionStart") != 2 || after.getInt("selectionEnd") != 2) errors += "show moved draft cursor"
        command("compose", "ㄋ")
        val composing = command("checkpoint")
        if (composing.getString("text") != "草稿ㄋ" || composing.getInt("composingStart") != 2 || composing.getInt("composingEnd") != 3)
            errors += "new composition not active at draft end"
        command("compose", "你好")
        command("commit", "你好")
        command("finish")
        SystemClock.sleep(750)
        val committed = command("checkpoint")
        report("positive-final-commit", committed)
        if (committed.getString("text") != "草稿你好") errors += "new commit not exact: ${committed.getString("text")}"
        if (committed.getInt("composingStart") != -1 || committed.getInt("composingEnd") != -1) errors += "new commit left composing span"
        assertTrue("Native committed-draft failures: $errors; before=$before; after=$after; committed=$committed", errors.isEmpty())
    }
}
