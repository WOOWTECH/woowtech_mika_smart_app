package com.wangzan101.mika.woowbot

import android.os.Bundle
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Provider contract only. These tests do not claim renderer/DOM or TalkBack coverage. */
@Suppress("DEPRECATION")
@RunWith(AndroidJUnit4::class)
class BotAccessibleWebViewProviderDeviceTest {
    private data class Call(val id: Int, val action: Int, val args: Bundle?)
    private class RecordingProvider : AccessibilityNodeProvider() {
        var node: (() -> AccessibilityNodeInfo?) = { editable() }
        var accepted = true
        val calls = mutableListOf<Call>()
        var extraInfo: AccessibilityNodeInfo? = null
        var extraArgs: Bundle? = null
        var extraKey: String? = null
        var extraId = 0
        var query: Pair<String, Int>? = null
        var focus: Int? = null
        val queryResult = listOf(AccessibilityNodeInfo.obtain())
        val focusResult = AccessibilityNodeInfo.obtain()
        override fun createAccessibilityNodeInfo(virtualViewId: Int) = node()
        override fun performAction(virtualViewId: Int, action: Int, arguments: Bundle?): Boolean {
            calls += Call(virtualViewId, action, arguments)
            return accepted
        }
        override fun findAccessibilityNodeInfosByText(text: String, virtualViewId: Int): List<AccessibilityNodeInfo> {
            query = text to virtualViewId
            return queryResult
        }
        override fun findFocus(focus: Int): AccessibilityNodeInfo {
            this.focus = focus
            return focusResult
        }
        override fun addExtraDataToAccessibilityNodeInfo(id: Int, info: AccessibilityNodeInfo, key: String, args: Bundle?) {
            extraId = id; extraInfo = info; extraKey = key; extraArgs = args
            info.extras.putString(key, "forwarded")
        }
    }

    @Test fun affectedProviderGateIsExact() {
        assertTrue(BotAccessibleWebView.needsEditableClickRepair(36, "com.android.webview", "133.0.6943.137"))
        for ((api, pkg, version) in listOf(
            Triple(35, "com.android.webview", "133.0.6943.137"),
            Triple(37, "com.android.webview", "133.0.6943.137"),
            Triple(36, "com.google.android.webview", "133.0.6943.137"),
            Triple(36, "com.android.webview", "133.0.6943.138"),
            Triple(36, "com.android.webview", "134.0.0.0"),
            Triple(36, null, null),
        )) assertFalse("unexpected gate: $api/$pkg/$version", BotAccessibleWebView.needsEditableClickRepair(api, pkg, version))
    }

    @Test fun editableClickUsesOneFocusWithoutClickReplay() {
        val base = RecordingProvider()
        val wrapper = BotEditableClickProvider(base) { true }
        assertTrue(wrapper.performAction(42, AccessibilityNodeInfo.ACTION_CLICK, Bundle()))
        assertEquals(listOf(Call(42, AccessibilityNodeInfo.ACTION_FOCUS, null)), base.calls)
    }

    @Test fun focusedEditableClickDoesNotRestartInput() {
        val base = RecordingProvider().apply { node = { editable().apply { isFocused = true } } }
        val wrapper = BotEditableClickProvider(base) { true }
        repeat(2) { assertTrue(wrapper.performAction(42, AccessibilityNodeInfo.ACTION_CLICK, null)) }
        assertTrue("repeat activation must not blur/refocus, click, or change selection", base.calls.isEmpty())
    }

    @Test fun rejectedFocusIsNotConvertedToSuccessOrRetried() {
        val base = RecordingProvider().apply { accepted = false }
        assertFalse(BotEditableClickProvider(base) { true }.performAction(42, AccessibilityNodeInfo.ACTION_CLICK, null))
        assertEquals(listOf(Call(42, AccessibilityNodeInfo.ACTION_FOCUS, null)), base.calls)
    }

    @Test fun nonEditableButtonClickIsForwardedExactlyOnceIncludingFailure() {
        val args = Bundle().apply { putString("sentinel", "button") }
        val base = RecordingProvider().apply { node = { editable().apply { isEditable = false } } }
        val wrapper = BotEditableClickProvider(base) { true }
        for (result in listOf(true, false)) {
            base.accepted = result
            base.calls.clear()
            assertEquals(result, wrapper.performAction(42, AccessibilityNodeInfo.ACTION_CLICK, args))
            assertEquals(listOf(Call(42, AccessibilityNodeInfo.ACTION_CLICK, args)), base.calls)
            assertSame(args, base.calls.single().args)
        }
    }

    @Test fun ineligibleNodesAndBackgroundHostKeepOriginalActions() {
        val variants: List<() -> AccessibilityNodeInfo?> = listOf(
            { null }, { editable().apply { isEnabled = false } },
            { editable().apply { isVisibleToUser = false } },
            { editable().apply { isFocusable = false } },
            { editable().apply { isClickable = false } },
            { editable().apply { removeAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_CLICK) } },
            { editable().apply { removeAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_FOCUS) } },
        )
        for (variant in variants) {
            val base = RecordingProvider().apply { node = variant }
            assertTrue(BotEditableClickProvider(base) { true }.performAction(42, AccessibilityNodeInfo.ACTION_CLICK, null))
            assertEquals(listOf(Call(42, AccessibilityNodeInfo.ACTION_CLICK, null)), base.calls)
        }
        val base = RecordingProvider()
        BotEditableClickProvider(base) { false }.performAction(42, AccessibilityNodeInfo.ACTION_CLICK, null)
        BotEditableClickProvider(base) { true }.performAction(AccessibilityNodeProvider.HOST_VIEW_ID, AccessibilityNodeInfo.ACTION_CLICK, null)
        assertEquals(listOf(Call(42, AccessibilityNodeInfo.ACTION_CLICK, null),
            Call(AccessibilityNodeProvider.HOST_VIEW_ID, AccessibilityNodeInfo.ACTION_CLICK, null)), base.calls)
    }

    @Test fun focusSelectionTextAndAccessibilityFocusAreForwardedUnchanged() {
        val base = RecordingProvider()
        val wrapper = BotEditableClickProvider(base) { true }
        val args = Bundle().apply { putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, 1) }
        for (action in listOf(AccessibilityNodeInfo.ACTION_FOCUS, AccessibilityNodeInfo.ACTION_CLEAR_FOCUS,
            AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS, AccessibilityNodeInfo.ACTION_SET_SELECTION,
            AccessibilityNodeInfo.ACTION_SET_TEXT, AccessibilityNodeInfo.ACTION_PASTE)) {
            base.calls.clear()
            assertTrue(wrapper.performAction(42, action, args))
            assertEquals(listOf(Call(42, action, args)), base.calls)
        }
    }

    @Test fun nodeQueriesFocusSearchAndExtraDataAreDelegated() {
        val base = RecordingProvider()
        val info = editable()
        base.node = { info }
        val wrapper = BotEditableClickProvider(base) { true }
        assertSame(info, wrapper.createAccessibilityNodeInfo(42))
        assertSame(base.queryResult, wrapper.findAccessibilityNodeInfosByText("fixture", 42))
        assertEquals("fixture" to 42, base.query)
        assertSame(base.focusResult, wrapper.findFocus(AccessibilityNodeInfo.FOCUS_INPUT))
        assertEquals(AccessibilityNodeInfo.FOCUS_INPUT, base.focus)
        val args = Bundle()
        wrapper.addExtraDataToAccessibilityNodeInfo(42, info, "fixture-extra", args)
        assertEquals(42, base.extraId)
        assertEquals("fixture-extra", base.extraKey)
        assertSame(info, base.extraInfo)
        assertSame(args, base.extraArgs)
        assertEquals("forwarded", info.extras.getString("fixture-extra"))
    }

    companion object {
        private fun editable() = AccessibilityNodeInfo.obtain().apply {
            isEditable = true; isEnabled = true; isVisibleToUser = true
            isFocusable = true; isClickable = true
            addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_CLICK)
            addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_FOCUS)
        }
    }
}
