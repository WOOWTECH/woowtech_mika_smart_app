package com.wangzan101.mika.woowbot

import android.os.Bundle
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Provider contract only. Actual focus, composition and IME windows remain device assertions. */
@RunWith(AndroidJUnit4::class)
class BotInputPreservingWebViewProviderDeviceTest {
    private data class Call(val id: Int, val action: Int, val args: Bundle?)
    private class Base : AccessibilityNodeProvider() {
        val calls = mutableListOf<Call>()
        var accepted = true
        var node: () -> AccessibilityNodeInfo? = { editable() }
        val queries = mutableListOf<Int>()
        var textQuery: Pair<String, Int>? = null
        val results = listOf(editable())
        var focus: Int? = null
        val focused = editable()
        var extra: Pair<Int, String>? = null
        var extraArgs: Bundle? = null
        override fun createAccessibilityNodeInfo(id: Int): AccessibilityNodeInfo? { queries += id; return node() }
        override fun performAction(id: Int, action: Int, args: Bundle?): Boolean {
            calls += Call(id, action, args); return accepted
        }
        override fun findAccessibilityNodeInfosByText(text: String, id: Int): List<AccessibilityNodeInfo> {
            textQuery = text to id; return results
        }
        override fun findFocus(focus: Int): AccessibilityNodeInfo { this.focus = focus; return focused }
        override fun addExtraDataToAccessibilityNodeInfo(id: Int, info: AccessibilityNodeInfo, key: String, args: Bundle?) {
            extra = id to key; extraArgs = args; info.extras.putString(key, "delegated")
        }
    }
    private class Fixture {
        val base = Base()
        var ready = true
        var visible = false
        var showAccepted = true
        var shows = 0
        val provider = BotRepeatedEditableClickProvider(base, { ready }, { visible }, { shows++; showAccepted })
    }

    @Test fun reproducedProviderPairsOnly() {
        assertTrue(BotInputPreservingWebView.needsRepeatedClickRepair(35, "com.android.webview", "124.0.6367.219"))
        assertTrue(BotInputPreservingWebView.needsRepeatedClickRepair(36, "com.android.webview", "133.0.6943.137"))
        assertTrue(BotInputPreservingWebView.needsRepeatedClickRepair(35, "com.android.webview", "161.0.8199.0"))
        assertTrue(BotInputPreservingWebView.needsRepeatedClickRepair(35, "com.google.android.webview", "124.0.6367.219"))
        for ((api, pkg, version) in listOf(
            Triple(36, "com.google.android.webview", "124.0.6367.219"),
            Triple(35, "com.google.android.webview", "124.0.6367.220"),
            Triple(35, "com.android.webview", "133.0.6943.137"),
            Triple(36, "com.android.webview", "124.0.6367.219"),
            Triple(37, "com.android.webview", "133.0.6943.137"),
            Triple(36, "com.google.android.webview", "133.0.6943.137"),
            Triple(35, "com.android.webview", "124.0.6367.220"),
            Triple(36, "com.android.webview", "133.0.6943.138"),
            Triple(36, "com.android.webview", "161.0.8199.0"),
            Triple(35, "com.android.webview", "161.0.8199.1"),
            Triple(35, "com.google.android.webview", "161.0.8199.0"),
            Triple(35, "com.google.android.webview", "158.0.8127.46"),
            Triple(36, null, null),
        )) assertFalse("unexpected gate $api/$pkg/$version", BotInputPreservingWebView.needsRepeatedClickRepair(api, pkg, version))
    }

    @Test fun firstClickIsDelegatedExactlyIncludingFailure() {
        val f = Fixture()
        f.base.node = { editable().apply { isFocused = false; isAccessibilityFocused = true } }
        val args = Bundle().apply { putString("sentinel", "first") }
        for (result in listOf(true, false)) {
            f.base.accepted = result; f.base.calls.clear()
            assertEquals(result, f.provider.performAction(42, AccessibilityNodeInfo.ACTION_CLICK, args))
            assertEquals(listOf(Call(42, AccessibilityNodeInfo.ACTION_CLICK, args)), f.base.calls)
            assertSame(args, f.base.calls.single().args)
        }
        assertEquals(0, f.shows)
    }

    @Test fun focusedClickWithVisibleImeDoesNotRestartOrReplay() {
        val f = Fixture().apply { visible = true }
        repeat(2) { assertTrue(f.provider.performAction(42, AccessibilityNodeInfo.ACTION_CLICK, null)) }
        assertTrue(f.base.calls.isEmpty())
        assertEquals(0, f.shows)
        assertEquals(listOf(42, 42), f.base.queries) // Re-read the current node for each action.
    }

    @Test fun focusedClickWithHiddenImeRequestsShowOnceWithoutFocusAction() {
        val f = Fixture()
        assertTrue(f.provider.performAction(42, AccessibilityNodeInfo.ACTION_CLICK, null))
        assertEquals(1, f.shows)
        assertTrue(f.base.calls.isEmpty())
        f.visible = true
        assertTrue(f.provider.performAction(42, AccessibilityNodeInfo.ACTION_CLICK, null))
        assertEquals(1, f.shows)
    }

    @Test fun rejectedImeRequestStaysFalseWithoutProviderFallback() {
        val f = Fixture().apply { showAccepted = false }
        assertFalse(f.provider.performAction(42, AccessibilityNodeInfo.ACTION_CLICK, null))
        assertEquals(1, f.shows)
        assertTrue(f.base.calls.isEmpty())
    }

    @Test fun focusedNoneditableButtonClickIsDelegatedExactlyOnce() {
        val f = Fixture()
        f.base.node = { editable().apply { isEditable = false } }
        val args = Bundle()
        for (result in listOf(true, false)) {
            f.base.accepted = result; f.base.calls.clear()
            assertEquals(result, f.provider.performAction(42, AccessibilityNodeInfo.ACTION_CLICK, args))
            assertEquals(listOf(Call(42, AccessibilityNodeInfo.ACTION_CLICK, args)), f.base.calls)
            assertSame(args, f.base.calls.single().args)
        }
        assertEquals(0, f.shows)
    }

    @Test fun missingIneligibleBackgroundAndHostNodesRemainDelegated() {
        val variants: List<() -> AccessibilityNodeInfo?> = listOf(
            { null }, { editable().apply { isFocused = false } }, { editable().apply { isEnabled = false } },
            { editable().apply { isVisibleToUser = false } }, { editable().apply { isFocusable = false } },
            { editable().apply { isClickable = false } },
            { editable().apply { removeAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_CLICK) } },
        )
        for (variant in variants) {
            val f = Fixture(); f.base.node = variant
            assertTrue(f.provider.performAction(42, AccessibilityNodeInfo.ACTION_CLICK, null))
            assertEquals(listOf(Call(42, AccessibilityNodeInfo.ACTION_CLICK, null)), f.base.calls)
            assertEquals(0, f.shows)
        }
        val f = Fixture().apply { ready = false }
        f.provider.performAction(42, AccessibilityNodeInfo.ACTION_CLICK, null)
        f.ready = true
        f.provider.performAction(AccessibilityNodeProvider.HOST_VIEW_ID, AccessibilityNodeInfo.ACTION_CLICK, null)
        assertEquals(listOf(Call(42, AccessibilityNodeInfo.ACTION_CLICK, null),
            Call(AccessibilityNodeProvider.HOST_VIEW_ID, AccessibilityNodeInfo.ACTION_CLICK, null)), f.base.calls)
        assertTrue(f.base.queries.isEmpty())
        assertEquals(0, f.shows)
    }

    @Test fun focusSelectionTextAndAccessibilityActionsRemainDelegated() {
        val f = Fixture()
        val args = Bundle().apply { putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, 1) }
        for (action in listOf(AccessibilityNodeInfo.ACTION_FOCUS, AccessibilityNodeInfo.ACTION_CLEAR_FOCUS,
            AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS, AccessibilityNodeInfo.ACTION_SET_SELECTION,
            AccessibilityNodeInfo.ACTION_SET_TEXT, AccessibilityNodeInfo.ACTION_PASTE)) {
            f.base.calls.clear()
            assertTrue(f.provider.performAction(42, action, args))
            assertEquals(listOf(Call(42, action, args)), f.base.calls)
            assertSame(args, f.base.calls.single().args)
        }
        assertTrue(f.base.queries.isEmpty())
        assertEquals(0, f.shows)
    }

    @Test fun queriesAndExtraDataAreDelegatedUnchanged() {
        val f = Fixture()
        val info = editable(); f.base.node = { info }
        assertSame(info, f.provider.createAccessibilityNodeInfo(42))
        assertSame(f.base.results, f.provider.findAccessibilityNodeInfosByText("fixture", 42))
        assertEquals("fixture" to 42, f.base.textQuery)
        assertSame(f.base.focused, f.provider.findFocus(AccessibilityNodeInfo.FOCUS_INPUT))
        assertEquals(AccessibilityNodeInfo.FOCUS_INPUT, f.base.focus)
        val args = Bundle()
        f.provider.addExtraDataToAccessibilityNodeInfo(42, info, "extra", args)
        assertEquals(42 to "extra", f.base.extra)
        assertSame(args, f.base.extraArgs)
        assertEquals("delegated", info.extras.getString("extra"))
        assertEquals(0, f.shows)
    }

    companion object {
        @Suppress("DEPRECATION")
        private fun editable() = AccessibilityNodeInfo.obtain().apply {
            isEditable = true; isFocused = true; isEnabled = true; isVisibleToUser = true
            isFocusable = true; isClickable = true
            addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_CLICK)
        }
    }
}
