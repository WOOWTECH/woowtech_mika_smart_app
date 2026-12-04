package com.wangzan101.mika.woowbot

import android.app.Instrumentation
import android.app.UiAutomation
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.view.WindowInsets
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.webkit.WebView
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger

/** Portrait-only native notice regression. Draft seeding is NOT keyboard typing evidence.
 * Only the initial editable ACTION_CLICK opens the IME; no focus/IME recovery or external launch.
 * Accessibility snapshots are bounded, non-atomic reads, without refresh/cache clearing.
 */
internal class PlayNoticeViewportProbe(
    private val inst: Instrumentation,
    private val auto: UiAutomation,
    private val view: WebView,
    private val requireScroll: Boolean,
    private val sameView: () -> Boolean,
    private val evaluate: (String) -> String?,
    private val activateTextarea: () -> Unit,
) {
    private val context = inst.targetContext
    private val pkg = "io.woowtech.assistant.dev"
    private val nonce = UUID.randomUUID().toString()
    private val draft = "notice-草稿"
    private val labels = mapOf(
        "help" to context.getString(R.string.bot_web_browser_option_help),
        "tail" to context.getString(R.string.bot_web_login_prompt),
        "browser" to context.getString(R.string.bot_web_open_service_in_browser),
        "dialog" to context.getString(R.string.bot_services_external),
        "session" to context.getString(R.string.bot_web_external_session_notice),
        "cancel" to context.getString(R.string.bot_services_cancel),
        "open" to context.getString(R.string.bot_services_open),
    )
    private val states = JSONArray()
    private val scrolls = JSONArray()
    private val evidence = JSONObject().put("schema", 2).put("scenario", if (requireScroll) "viewport" else "viewport-fit")
        .put("requiresScroll", requireScroll)
        .put("fieldId", "composer").put("fieldKind", "textarea").put("orientation", "portrait")
        .put("status", "failed").put("phase", "admission")
        .put("draftSeedMethod", "synthetic_document_seed").put("webTextInjection", true)
        .put("keyboardTypingVerified", false).put("manualConnections", 0)
        .put("states", states).put("scrollActions", scrolls)
        .put("browserActions", 0).put("cancelActions", 0).put("confirmActions", 0)
    private var hostWindow = -1
    private var timeOrigin = 0.0

    fun run() {
        var primary: Throwable? = null
        var monitorAdded = false
        val launches = AtomicInteger()
        // Passive observer of this instrumented app's startActivity calls, not a blocker.
        val monitor = object : Instrumentation.ActivityMonitor() {
            override fun onStartActivity(intent: Intent): Instrumentation.ActivityResult? {
                launches.incrementAndGet()
                return null
            }
        }
        val cleanup = JSONObject().put("monitorRemoved", false)
        evidence.put("cleanup", cleanup)
        try {
            val args = InstrumentationRegistry.getArguments()
            check(args.getString("observePlayNoticeViewport") == "true" &&
                args.getString("playNoticeFreshEmulator") == "true") { "Explicit disposable viewport opt-in required" }
            val method = if (requireScroll) "playLoginNoticeScrollAndCancelPreservesDraft" else "playLoginNoticeCancelPreservesDraft"
            check(args.getString("class") == "com.wangzan101.mika.woowbot.BotWebExistingTalkBackDeviceTest#$method")
            check(BuildConfig.DEBUG && BuildConfig.PLAY_EDITION && context.packageName == pkg)
            check(Build.VERSION.SDK_INT == 35 && Build.HARDWARE in setOf("ranchu", "goldfish"))
            check(context.resources.configuration.orientation == Configuration.ORIENTATION_PORTRAIT)
            val expectedScale = if (requireScroll) 2.0f else 1.0f
            check(args.getString("playNoticeFontScale") == expectedScale.toString())
            var actualScale = 0f
            inst.runOnMainSync { actualScale = view.resources.configuration.fontScale }
            evidence.put("fontScale", actualScale.toDouble())
            check(actualScale == expectedScale) { "Notice font-scale configuration mismatch" }
            // Wrapper connects this exact instance with DONT_SUPPRESS, without changing serviceInfo.
            check(args.getString("observeExistingTalkBack") == "true")
            check(inst.getUiAutomation(UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES) === auto)
            inst.addMonitor(monitor)
            monitorAdded = true

            val initial = state("initial")
            check(initial.getJSONObject("dom").getBoolean("emptyFields"))
            check(initial.getJSONObject("dom").getBoolean("synthetic"))
            timeOrigin = initial.getJSONObject("dom").getDouble("timeOrigin")
            hostWindow = initial.getJSONObject("native").getInt("windowId")
            check(hostWindow >= 0)
            evidence.put("phase", "notice-admission")
            awaitTree(hostWindow) { tree -> tree.has("help") && tree.has("browser") && tree.has("tail") }.use {
                evidence.put("noticeHelpObserved", true).put("browserActionObserved", true)
            }
            evidence.put("phase", "draft-seed")
            check(evaluate("""(()=>{if(location.origin!=='https://web-entry-fixture.invalid'||document.title!=='輸入測試'||
                document.querySelector('#composer').value!==''||document.querySelector('#editor').textContent!==''||
                window.__playNoticeNonce!==undefined)return false;
                window.__playNoticeNonce=${JSONObject.quote(nonce)};
                document.querySelector('#composer').value=${JSONObject.quote(draft)};return true})()""".trimIndent()) == "true")
            checkedState("seeded")
            evidence.put("phase", "initial-editable-click")
            activateTextarea() // Existing strict first activation; never manual InputConnection.
            val imeDeadline = SystemClock.elapsedRealtime() + 12_000
            while (!nativeState().getBoolean("imeVisible") && SystemClock.elapsedRealtime() < imeDeadline)
                SystemClock.sleep(100)
            checkedState("imeShown", requireIme = true)

            evidence.put("phase", "notice-scroll")
            if (requireScroll) scrollNotice() else {
                awaitTree(hostWindow) { it.noticeContainer() >= 0 }.use { tree ->
                    val container = tree.nodes[tree.noticeContainer()]
                    check(!container.isScrollable && container.actionList.none {
                        it.id == AccessibilityNodeInfo.ACTION_SCROLL_FORWARD || it.id == AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
                    }) { "Fit case unexpectedly overflows" }
                    for (key in listOf("help", "tail", "browser")) {
                        val label = tree.nodes[tree.matches(key, true).single()]
                        check(bounds(container).contains(bounds(label))) { "Notice control is clipped" }
                    }
                    evidence.put("fitWithoutScrolling", true)
                }
            }
            checkedState("helpTail", requireIme = true)
            // The last help text follows the browser action. Scroll back only if necessary.
            var browserReached = false
            repeat(8) {
                if (!browserReached) awaitTree(hostWindow) { it.noticeContainer() >= 0 }.use { tree ->
                    if (tree.has("browser", visible = true)) browserReached = true
                    else scroll(tree, AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD)
                }
            }
            check(browserReached) { "Browser action not reachable within bounded notice scrolls" }
            checkedState("browserReady", requireIme = true)
            evidence.put("phase", "browser-confirmation")
            awaitTree(hostWindow) { it.has("browser", visible = true) }.use { click(it, "browser") }
            awaitTree(null) { it.has("dialog", true) && it.has("session", true) &&
                it.has("cancel", true) && it.has("open", true) }.use { tree ->
                check(tree.windowId != hostWindow) { "External confirmation did not create its dialog window" }
                evidence.put("dialogObserved", true).put("dialogWindowId", tree.windowId)
                checkedState("dialog")
                evidence.put("phase", "cancel")
                click(tree, "cancel")
            }
            awaitTree(hostWindow) { !it.has("dialog") && it.noticeContainer() >= 0 }.use { }
            checkedState("cancelled")
            check(launches.get() == 0) { "Unexpected app startActivity attempt" }
            evidence.put("sameWebView", true).put("sameDocument", true).put("draftPreserved", true)
                .put("noExternalLaunch", true).put("helpTailReached", true).put("phase", "complete")
        } catch (failure: Throwable) {
            primary = failure
            evidence.put("errorType", failure.javaClass.simpleName)
        } finally {
            fun attempt(action: () -> Unit) {
                try { action() } catch (failure: Throwable) {
                    cleanup.put("errorType", failure.javaClass.simpleName)
                    val original = primary
                    if (original == null) primary = failure else if (original !== failure) original.addSuppressed(failure)
                }
            }
            if (monitorAdded) attempt { inst.removeMonitor(monitor); cleanup.put("monitorRemoved", true) }
            evidence.put("activityLaunchAttempts", launches.get())
                .put("activityMonitorScope", "instrumented_app_startActivity")
            attempt { check(launches.get() == 0) { "Unexpected activity launch during observation" } }
            evidence.put("status", if (primary == null) "passed" else "failed")
            attempt {
                val encoded = evidence.toString()
                check(encoded.toByteArray(Charsets.UTF_8).size <= 32 * 1024) { "Notice receipt cap" }
                inst.sendStatus(2, Bundle().apply { putString("play_notice_result", encoded) })
            }
        }
        primary?.let { throw it }
    }

    private fun nativeState(): JSONObject {
        var result: JSONObject? = null
        inst.runOnMainSync {
            val node = AccessibilityNodeInfo(view)
            try {
                val insets = view.rootWindowInsets
                result = JSONObject().put("windowId", node.windowId).put("width", view.width).put("height", view.height)
                    .put("attached", view.isAttachedToWindow).put("shown", view.isShown)
                    .put("viewFocused", view.hasFocus()).put("windowFocused", view.hasWindowFocus())
                    .put("imeKnown", insets != null).put("imeVisible", insets?.isVisible(WindowInsets.Type.ime()) == true)
            } finally { node.recycle() }
        }
        return checkNotNull(result)
    }

    private fun state(name: String): JSONObject {
        val encoded = evaluate("""JSON.stringify((()=>{const a=document.querySelector('#composer'),b=document.querySelector('#editor');
            return {synthetic:location.origin==='https://web-entry-fixture.invalid'&&document.title==='輸入測試',
            timeOrigin:performance.timeOrigin,nonceMatches:window.__playNoticeNonce===${JSONObject.quote(nonce)},
            emptyFields:a.value===''&&b.textContent==='',draftMatches:a.value===${JSONObject.quote(draft)},
            otherFieldEmpty:b.textContent==='',activeField:document.activeElement===a,documentFocused:document.hasFocus(),
            eventCount:window.events.length,submitCount:window.submitCount,buttonCount:window.buttonCount,
            selectionStart:a.selectionStart,selectionEnd:a.selectionEnd}})())""".trimIndent())
        val dom = JSONObject(JSONTokener(checkNotNull(encoded)).nextValue() as String)
        return JSONObject().put("name", name).put("elapsedRealtime", SystemClock.elapsedRealtime())
            .put("sameWebView", sameView()).put("native", nativeState()).put("dom", dom).also { states.put(it) }
    }

    private fun checkedState(name: String, requireIme: Boolean = false): JSONObject {
        val result = state(name)
        val dom = result.getJSONObject("dom")
        val native = result.getJSONObject("native")
        check(result.getBoolean("sameWebView") && dom.getBoolean("synthetic") && dom.getBoolean("nonceMatches"))
        check(dom.getDouble("timeOrigin") == timeOrigin && dom.getBoolean("draftMatches") && dom.getBoolean("otherFieldEmpty"))
        check(dom.getInt("eventCount") == 0 && dom.getInt("submitCount") == 0 && dom.getInt("buttonCount") == 0)
        check(native.getInt("windowId") == hostWindow && native.getBoolean("attached") && native.getBoolean("shown"))
        check(native.getInt("width") > 0 && native.getInt("height") > 0) { "WebView lost its viewport" }
        if (requireIme) check(native.getBoolean("imeKnown") && native.getBoolean("imeVisible") &&
            native.getBoolean("windowFocused") && dom.getBoolean("activeField") && dom.getBoolean("documentFocused"))
        return result
    }

    private inner class Tree(val nodes: List<AccessibilityNodeInfo>, val parents: List<Int>) : AutoCloseable {
        val windowId get() = nodes.first().windowId
        fun matches(key: String, visible: Boolean = false): List<Int> = nodes.indices.filter { i ->
            val n = nodes[i]
            n.packageName?.toString() == pkg && (!visible || (n.isVisibleToUser && !bounds(n).isEmpty)) &&
                (n.text?.toString() == labels.getValue(key) || n.contentDescription?.toString() == labels.getValue(key))
        }
        fun has(key: String, visible: Boolean = false): Boolean {
            val found = matches(key, visible)
            check(found.size <= 1) { "Ambiguous native notice label: $key" }
            return found.size == 1
        }
        fun noticeContainer(): Int {
            val containers = mutableSetOf<Int>()
            for (key in listOf("help", "tail", "browser")) for (label in matches(key)) {
                var i = parents[label]
                while (i >= 0) {
                    if (nodes[i].className?.toString() == "android.widget.ScrollView") { containers += i; break }
                    i = parents[i]
                }
            }
            check(containers.size <= 1) { "Ambiguous notice scroll container" }
            return containers.singleOrNull() ?: -1
        }
        fun diagnostic(): JSONObject = JSONObject().put("scope", "native_metadata_no_document_text")
            .put("complete", nodes.size <= 32).put("nodeCount", nodes.size)
            .put("windowId", windowId).put("nodes", JSONArray().also { rows ->
                nodes.take(32).forEachIndexed { index, node ->
                    val rect = bounds(node)
                    rows.put(JSONObject().put("index", index).put("parent", parents[index])
                        .put("class", node.className?.toString()?.take(96))
                        .put("packageMatches", node.packageName?.toString() == pkg)
                        .put("visible", node.isVisibleToUser).put("enabled", node.isEnabled)
                        .put("scrollable", node.isScrollable).put("childCount", node.childCount)
                        .put("actions", JSONArray(node.actionList.take(24).map { it.id }))
                        .put("bounds", JSONArray(listOf(rect.left, rect.top, rect.right, rect.bottom)))
                        .put("labelKeys", JSONArray(labels.keys.filter { key ->
                            node.text?.toString() == labels.getValue(key) ||
                                node.contentDescription?.toString() == labels.getValue(key)
                        })))
                }
            })
        override fun close() { nodes.forEach { it.recycle() } }
    }

    private fun bounds(node: AccessibilityNodeInfo) = Rect().also { node.getBoundsInScreen(it) }

    private class IncompleteTree : RuntimeException()

    private fun awaitTree(windowId: Int?, ready: (Tree) -> Boolean): Tree {
        evidence.remove("lastUnreadyNativeTree")
        evidence.remove("lastNativeRoot")
        val deadline = SystemClock.elapsedRealtime() + 12_000
        var polls = 0
        var lastCount = 0
        while (SystemClock.elapsedRealtime() < deadline) {
            polls++
            val root = auto.rootInActiveWindow
            evidence.put("lastNativeRoot", JSONObject().put("elapsedRealtime", SystemClock.elapsedRealtime())
                .put("present", root != null).put("windowId", root?.windowId ?: -1)
                .put("packageMatches", root?.packageName?.toString() == pkg)
                .put("expectedWindowMatches", root != null && (windowId == null || root.windowId == windowId)))
            if (root != null) {
                val nodes = mutableListOf<AccessibilityNodeInfo>()
                val parents = mutableListOf<Int>()
                var retained = false
                try {
                    if (root.packageName?.toString() == pkg && root.windowId >= 0 &&
                        (windowId == null || root.windowId == windowId)) {
                        fun visit(node: AccessibilityNodeInfo, parent: Int, depth: Int) {
                            check(nodes.size < 256 && depth <= 32 && SystemClock.elapsedRealtime() < deadline) { "Native notice tree cap" }
                            check(node.windowId == root.windowId) { "Cross-window native tree" }
                            val index = nodes.size
                            nodes += AccessibilityNodeInfo.obtain(node); parents += parent
                            // Only the native notice/dialog is queried here, never the document/IME tree.
                            if (node.packageName?.toString() != pkg || node.className?.toString() == "android.webkit.WebView") return
                            for (i in 0 until node.childCount) {
                                val child = node.getChild(i) ?: throw IncompleteTree()
                                try { visit(child, index, depth + 1) } finally { child.recycle() }
                            }
                        }
                        visit(root, -1, 0)
                        lastCount = nodes.size
                        val tree = Tree(nodes, parents)
                        if (ready(tree)) { retained = true; return tree }
                        evidence.put("lastUnreadyNativeTree", tree.diagnostic()
                            .put("capturedElapsedRealtime", SystemClock.elapsedRealtime()).put("poll", polls))
                    }
                } catch (_: IncompleteTree) {
                    // Readiness only: discard the incomplete snapshot, never repeat an action.
                } finally {
                    root.recycle()
                    if (!retained) nodes.forEach { it.recycle() }
                    evidence.put("lastNativeQuery", JSONObject().put("polls", polls).put("nodes", lastCount)
                        .put("elapsedRealtime", SystemClock.elapsedRealtime()))
                }
            }
            SystemClock.sleep(100)
        }
        throw AssertionError("Native notice readiness deadline")
    }

    private fun scrollNotice() {
        var reachedEnd = false
        repeat(8) {
            if (!reachedEnd) awaitTree(hostWindow) { it.noticeContainer() >= 0 }.use { tree ->
                val container = tree.nodes[tree.noticeContainer()]
                if (container.actionList.none { it.id == AccessibilityNodeInfo.ACTION_SCROLL_FORWARD }) {
                    check(tree.has("tail", true)) { "Login help end not visible at notice end" }
                    reachedEnd = true
                } else scroll(tree, AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)
            }
        }
        check(reachedEnd && scrolls.length() > 0) { "Notice did not demonstrate bounded scrolling to its end" }
    }

    private fun scroll(tree: Tree, action: Int) {
        check(scrolls.length() < 12) { "Notice action cap" }
        val target = tree.nodes[tree.noticeContainer()]
        check(target.packageName?.toString() == pkg && target.windowId == hostWindow && target.isVisibleToUser && target.isEnabled)
        check(target.actionList.any { it.id == action }) { "Requested notice scroll unavailable" }
        val record = JSONObject().put("action", action).put("attempts", 1).put("windowId", hostWindow)
        scrolls.put(record)
        val event = auto.executeAndWaitForEvent({
            val accepted = target.performAction(action)
            record.put("accepted", accepted)
            check(accepted) { "Single notice scroll rejected" }
        }, { event ->
            if (event.eventType != AccessibilityEvent.TYPE_VIEW_SCROLLED || event.windowId != hostWindow ||
                event.packageName?.toString() != pkg) false
            else {
                val source = event.source
                try { source != null && source == target } finally { source?.recycle() }
            }
        }, 5_000)
        try {
            record.put("scrollEventObserved", true).put("scrollY", event.scrollY).put("maxScrollY", event.maxScrollY)
            check(event.maxScrollY > 0 && event.scrollY >= 0) { "Scroll event did not expose an overflowing notice" }
        } finally { event.recycle() }
    }

    private fun click(tree: Tree, key: String) {
        val source = tree.matches(key, true).single()
        var target = source
        while (target >= 0 && tree.nodes[target].actionList.none { it.id == AccessibilityNodeInfo.ACTION_CLICK })
            target = tree.parents[target]
        check(target >= 0)
        val node = tree.nodes[target]
        check(node.packageName?.toString() == pkg && node.windowId == tree.windowId && node.isEnabled && node.isVisibleToUser)
        evidence.put("${key}Actions", 1)
        val accepted = node.performAction(AccessibilityNodeInfo.ACTION_CLICK)
        evidence.put("${key}Accepted", accepted)
        check(accepted) { "Single $key click rejected" }
    }
}
