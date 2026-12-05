package com.wangzan101.mika.woowbot

import android.app.UiAutomation
import android.app.Instrumentation
import android.content.ComponentName
import android.content.Intent
import android.os.*
import android.provider.Settings
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import android.webkit.WebView
import android.view.View
import android.view.ViewGroup
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Test
import org.junit.runner.RunWith
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** Preselected hosts in separate fresh AVDs. Controls never substitute for product acceptance. */
@RunWith(AndroidJUnit4::class)
class GboardClipboardHostComparisonDeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val context = inst.targetContext
    @Test fun productTextareaBodyOnboarding() = runHost("product")
    @Test fun nativeEditTextBodyOnboarding() = runHost("native")
    @Test fun platformTextareaBodyOnboarding() = runHost("platform")

    @Test fun platformBodyEnableWithRefresh() = runHost("platform", GboardPanelControls.EnableRefreshArm.REFRESH)
    @Test fun platformBodyEnableSnapshotOnly() = runHost("platform", GboardPanelControls.EnableRefreshArm.SNAPSHOT_ONLY)
    @Test fun platformBodyEnableFocusIdentity() = runHost("platform", GboardPanelControls.EnableRefreshArm.IDENTITY_REFRESH)

    @Test fun productFocusedClipboardPaste() = runHost("product", focusedPaste = true)
    @Test fun platformFocusedClipboardPaste() = runHost("platform", focusedPaste = true)

    private fun runHost(host: String, refreshArm: GboardPanelControls.EnableRefreshArm? = null,
        focusedPaste: Boolean = false) {
        val args = InstrumentationRegistry.getArguments()
        val policyArg = args.getString("enableObservationPolicy")
        val policy = GboardEnableObservation.Policy.values().single { it.wire == (policyArg ?: "full") }
        check(policyArg == null || focusedPaste) { "Observation policy is focused-method only" }
        check(!focusedPaste || (host in setOf("product", "platform") && refreshArm == null))
        check(args.getString("focusedClipboardPaste") == if (focusedPaste) "true" else null)
        val method = if (focusedPaste) host + "FocusedClipboardPaste" else refreshArm?.method ?: when (host) {
            "product" -> "productTextareaBodyOnboarding"
            "native" -> "nativeEditTextBodyOnboarding"
            "platform" -> "platformTextareaBodyOnboarding"
            else -> error("Unknown preselected host")
        }
        val webHost = host != "native"
        val platform = host == "platform"
        check(args.getString("class") == javaClass.name + "#" + method)
        for (flag in listOf("observeClipboardEnable", "gboardClipboardOnboardingButton", "gboardPanelsDisposable",
            "observeGboardKeyboard", "gboardProbeFreshEmulator", "gboardProbeSyntheticImeDisabled")) check(args.getString(flag) == "true")
        check(args.getString("clipboardHost") == host)
        val identity = refreshArm == GboardPanelControls.EnableRefreshArm.IDENTITY_REFRESH
        check(args.getString("observeClipboardFocusIdentity") == if (identity) "true" else null)
        if (refreshArm == null) {
            check(args.getString("observeClipboardRefresh") == null && args.getString("clipboardEnableRefreshArm") == null)
        } else {
            check(host == "platform" && args.getString("observeClipboardRefresh") == "true")
            check(args.getString("clipboardEnableRefreshArm") == refreshArm.wire)
        }
        if (webHost) check(args.getString("expectedProductWebView") == if (platform) "platform" else "preserving")
        check(BuildConfig.DEBUG && BuildConfig.PLAY_EDITION && Build.VERSION.SDK_INT == 35)
        check(Build.HARDWARE in setOf("ranchu", "goldfish") && context.packageName == "io.woowtech.assistant.dev")
        check(inst.context.packageName == context.packageName + ".test")
        selectedIme()
        val reader = ExistingTalkBackFixture()
        val observation = GboardEnableObservation(host, policy)
        val result = JSONObject().put("schema", if (webHost) 2 else 1).put("host", host).put("method", method)
            .put("productAcceptance", false).put("diagnosticOnly", true)
            .put("manualConnections", 0).put("actionRetries", 0)
        if (refreshArm != null) result.put("refreshComparison", refreshArm.receipt())
        if (identity) result.put("focusIdentityRevision", 1)
        if (focusedPaste) result.put("focusedPasteRevision", 1)
        if (policy != GboardEnableObservation.Policy.FULL) result.put("enableObservationPolicy", policy.wire)
        val cleanup = JSONObject(); result.put("cleanup", cleanup)
        var product: BotWebImeAccessibilityDeviceTest? = null
        var native: NativeClient? = null
        var primary: Throwable? = null
        var readerStarted = false
        try {
            readerStarted = true
            reader.setUp(when (host) { "product" -> "before-WebView"; "platform" -> "before-platform-WebView"; else -> "before-native" })
            if (webHost) {
                product = BotWebImeAccessibilityDeviceTest().apply {
                    automationFlags = ExistingTalkBackFixture.AUTOMATION_FLAGS
                    // Explicit comparison opt-in; the exact selector/observeClipboardEnable gates above apply.
                    observeClipboardSetupReadiness = true
                    usePlatformWebViewForFixture = platform
                    expectedWebViewClass = if (platform) WebView::class.java else BotInputPreservingWebView::class.java
                }
                product.setUp(); product.requireExpectedHost()
                result.put("webViewIdentity", product.clipboardWebViewIdentity())
                reader.assertReady(if (platform) "platform-ready" else "product-ready")
                product.gboardTextareaClipboardOnboardingDraft(observation, refreshArm, focusedPaste)
            } else {
                native = NativeClient()
                native.launch()
                result.put("nativeIdentity", native.identity())
                reader.assertReady("native-ready")
                nativeFlow(native, observation)
            }
        } catch (failure: Throwable) { primary = failure }
        finally {
            fun attempt(name: String, operation: () -> Unit) {
                try { operation(); cleanup.put(name, true) }
                catch (failure: Throwable) {
                    cleanup.put(name, false).put(name + "ErrorType", failure.javaClass.simpleName)
                    if (primary == null) primary = failure else primary!!.addSuppressed(failure)
                }
            }
            if (readerStarted) attempt("readerAfter") { reader.assertReady("after-assertions") }
            attempt("observationQuiescent") { observation.assertQuiescent() }
            if (focusedPaste) {
                result.put("lateDeliveryRevision", 1).put("lateDelivery", GboardPanelControls.lateDeliverySummary())
                try {
                    GboardPanelControls.assertLateDeliveryQuiescent()
                    result.put("lateDeliveryQuiescent", true)
                } catch (failure: Throwable) {
                    result.put("lateDeliveryQuiescent", false)
                    if (primary == null) primary = failure else primary!!.addSuppressed(failure)
                }
                result.put("setupWitness", ClipboardSetupFailureObservation.summary())
                try {
                    ClipboardSetupFailureObservation.assertQuiescent()
                    result.put("setupWitnessQuiescent", true)
                } catch (failure: Throwable) {
                    result.put("setupWitnessQuiescent", false)
                    if (primary == null) primary = failure else primary!!.addSuppressed(failure)
                }
            }
            attempt("hostClosed") { product?.tearDown(); native?.close() }
            if (native != null) result.put("nativeCleanup", native.cleanup)
            if (readerStarted) attempt("readerAfterCleanup") { reader.assertReady(when (host) {
                "product" -> "after-WebView-cleanup"; "platform" -> "after-platform-WebView-cleanup"; else -> "after-native-cleanup"
            }) }
            attempt("settingsUnchanged") { reader.verifyUnchanged(); selectedIme() }
            if (product != null) try {
                result.put("setupReadiness", product.clipboardSetupReadinessSummary())
            } catch (failure: Throwable) {
                result.put("setupReadiness", JSONObject().put("schema", 1).put("status", "unavailable"))
                if (primary == null) primary = failure else primary!!.addSuppressed(failure)
            }
            result.put("observation", observation.summary()).put("status", if (primary == null) "passed" else "failed")
            if (primary != null) result.put("failureType", primary!!.javaClass.simpleName)
            try {
                check(result.toString().toByteArray().size <= 16*1024)
                inst.sendStatus(2, Bundle().apply {
                    putString(if (focusedPaste) "gboard_clipboard_focused_paste_result" else if (identity) "gboard_clipboard_identity_result" else if (refreshArm == null)
                        "gboard_clipboard_host_result" else "gboard_clipboard_refresh_result", result.toString())
                })
            } catch (failure: Throwable) { if (primary == null) primary = failure else primary!!.addSuppressed(failure) }
        }
        primary?.let { throw it }
    }

    private fun selectedIme() = check(ComponentName.unflattenFromString(Settings.Secure.getString(context.contentResolver,
        Settings.Secure.DEFAULT_INPUT_METHOD)) == ComponentName("com.google.android.inputmethod.latin", "com.android.inputmethod.latin.LatinIME"))

    private fun nativeFlow(client: NativeClient, observation: GboardEnableObservation) {
        val auto = inst.getUiAutomation(ExistingTalkBackFixture.AUTOMATION_FLAGS)
        val saved = requireNotNull(auto.serviceInfo)
        val modified = Parcel.obtain().let { parcel ->
            try { saved.writeToParcel(parcel, 0); parcel.setDataPosition(0)
                android.accessibilityservice.AccessibilityServiceInfo.CREATOR.createFromParcel(parcel)
            } finally { parcel.recycle() }
        }
        modified.flags = saved.flags or android.accessibilityservice.AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
        val evidence = JSONObject().put("schema", 1).put("host", "native").put("panel", "clipboard-draft")
            .put("phase", "native-activation").put("states", JSONArray()).put("historyCleanupRequested", false)
            .put("clipboardAccessProcess", "native_foreground_host")
            .put("clipboardEnableControl", "onboarding-button").put("clipboardWritten", false)
        val expected = "面板測試🙂"
        var wrote = false
        var primary: Throwable? = null
        try {
            auto.serviceInfo = modified
            check(auto.serviceInfo?.flags == modified.flags)
            val initial = client.awaitReady(false)
            evidence.put("fieldActivationAttempts", 1)
            client.fieldAction(auto, initial.getInt("windowId"), false)
            client.awaitReady(true)
            val window = client.state().getInt("windowId")
            fun snapshot(name: String, value: String): JSONObject {
                val s = client.state(); evidence.getJSONArray("states").put(JSONObject().put("name", name).put("native", s))
                check(s.getInt("windowId") == window && s.getBoolean("attached") && s.getBoolean("shown"))
                check(s.getBoolean("viewFocus") && s.getBoolean("windowFocus") && !s.getBoolean("unexpectedText"))
                check(s.getString("value") == value && s.getInt("valueLength") == value.length && s.getInt("focusout") == 0)
                return s
            }
            val before = snapshot("before", ""); check(before.getInt("inputs") == 0)
            observation.bindNative { deadline, active, receive -> client.asyncState(deadline, active, receive) }
            val controls = GboardPanelControls(auto, evidence, enableObservation = observation)
            evidence.put("clipboardInitiallyEmpty", client.clipboard(4).getBoolean("clipboardInitiallyEmpty"))
            check(evidence.getBoolean("clipboardInitiallyEmpty"))
            controls.action("open_clipboard_panel", setOf("Clipboard"))
            controls.enableClipboard(onboardingButton = true)
            check(snapshot("panelReady", "").getInt("inputs") == 0)
            wrote = true // Cleanup also attempted if the write reply is lost.
            evidence.put("clipboardWritten", client.clipboard(5).getBoolean("clipboardWritten"))
            controls.action("paste_clipboard_tile", setOf(expected), inClipboard = true)
            evidence.put("phase", "native-delivery")
            client.awaitValue(expected)
            val delivered = snapshot("delivered", expected)
            check(delivered.getInt("inputs") > 0 && delivered.getInt("selectionStart") == expected.length && delivered.getInt("selectionEnd") == expected.length)
            client.hide(); client.awaitIme(false)
            val hidden = snapshot("hidden", expected)
            evidence.put("reopenActions", 1)
            client.fieldAction(auto, window, true); client.awaitIme(true)
            val reopened = snapshot("reopened", expected)
            for (s in listOf(hidden, reopened)) for (key in listOf("value", "valueLength", "inputs", "focusout", "selectionStart", "selectionEnd"))
                check(s.get(key) == delivered.get(key))
            evidence.put("phase", "complete")
        } catch (failure: Throwable) { primary = failure }
        finally {
            fun attempt(name: String, operation: () -> Unit) {
                try { operation() } catch (failure: Throwable) {
                    evidence.put(name+"ErrorType", failure.javaClass.simpleName)
                    if (primary == null) primary = failure else primary!!.addSuppressed(failure)
                }
            }
            if (wrote) attempt("clipboardCleanup") {
                val cleaned = client.clipboard(6)
                evidence.put("clipboardCleared", cleaned.getBoolean("clipboardCleared"))
                    .put("clipboardEmptyAfter", cleaned.getBoolean("clipboardEmptyAfter"))
                check(evidence.getBoolean("clipboardCleared") && evidence.getBoolean("clipboardEmptyAfter"))
            }
            attempt("automationRestore") { auto.serviceInfo = saved }
            attempt("automationVerify") {
                val current = requireNotNull(auto.serviceInfo)
                check(current.flags == saved.flags && current.eventTypes == saved.eventTypes && current.feedbackType == saved.feedbackType &&
                    current.notificationTimeout == saved.notificationTimeout && current.packageNames?.toList() == saved.packageNames?.toList())
                evidence.put("automationRestoreVerified", true)
            }
            evidence.put("status", if (primary == null) "passed" else "failed")
            try { check(evidence.toString().toByteArray().size <= 32*1024)
                inst.sendStatus(2, Bundle().apply { putString("gboard_native_clipboard_result", evidence.toString()) })
            } catch (failure: Throwable) { if (primary == null) primary = failure else primary!!.addSuppressed(failure) }
        }
        primary?.let { throw it }
    }

    private inner class NativeClient {
        private val nonce = UUID.randomUUID().toString()
        private var instance: String? = null
        private var commands: ResultReceiver? = null
        private var pid = -1
        private var uid = -1
        private var launched = false
        val cleanup = JSONObject()
        fun launch() {
            val latch = CountDownLatch(1); val response = AtomicReference<Bundle?>(); val active = AtomicBoolean(true)
            val reply = object: ResultReceiver(Handler(Looper.getMainLooper())) {
                override fun onReceiveResult(code: Int, data: Bundle?) { if (active.get()) { response.compareAndSet(null, data); latch.countDown() } }
            }
            launched = true
            context.startActivity(Intent(NativeClipboardControlActivity.ACTION)
                .setComponent(ComponentName(inst.context.packageName, NativeClipboardControlActivity::class.java.name))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra("nonce", nonce)
                .putExtra("created", NativeClipboardControlActivity.frameworkReceiver(reply)))
            try { check(latch.await(8, TimeUnit.SECONDS)) { "Native create ACK absent" } }
            finally { active.set(false) }
            val data = requireNotNull(response.get()); check(data.getString("nonce") == nonce && data.getString("request") == "created")
            check(data.getBoolean("savedStateNull")); instance = requireNotNull(data.getString("instance"))
            pid = data.getInt("pid"); uid = data.getInt("uid")
            check(pid > 0 && pid != Process.myPid() && uid != Process.myUid())
            commands = requireNotNull(data.getParcelable("commands", ResultReceiver::class.java))
            check(commands!!.javaClass == ResultReceiver::class.java)
        }
        fun identity() = JSONObject().put("differentProcess", pid > 0 && pid != Process.myPid()).put("differentUid", uid != Process.myUid())
            .put("savedStateNull", true).put("pid", pid).put("instance", instance).put("testPackage", inst.context.packageName)
        private fun send(code: Int, deadline: Long, receive: (Int, Bundle) -> Unit) {
            val request = UUID.randomUUID().toString()
            val reply = object: ResultReceiver(Handler(Looper.getMainLooper())) {
                override fun onReceiveResult(result: Int, data: Bundle?) {
                    if (SystemClock.elapsedRealtime() >= deadline || data == null) return
                    if (data.getString("nonce") != nonce || data.getString("instance") != instance || data.getString("request") != request ||
                        data.getInt("pid") != pid || data.getInt("uid") != uid) return
                    receive(result, data)
                }
            }
            requireNotNull(commands).send(code, Bundle().apply {
                putString("nonce", nonce); putString("instance", instance); putString("request", request)
                putLong("deadline", deadline)
                putParcelable("reply", NativeClipboardControlActivity.frameworkReceiver(reply))
            })
        }
        private fun command(code: Int): Bundle {
            check(Looper.myLooper() != Looper.getMainLooper())
            val latch = CountDownLatch(1); val result = AtomicReference<Bundle?>(); val ok = AtomicBoolean(false)
            val active = AtomicBoolean(true)
            send(code, SystemClock.elapsedRealtime()+3000) { actual, data -> if (active.get() && result.compareAndSet(null,data)) { ok.set(actual==code); latch.countDown() } }
            try { check(latch.await(3,TimeUnit.SECONDS)) { "Native reply timeout" }; check(ok.get()); return requireNotNull(result.get()) }
            finally { active.set(false) }
        }
        fun asyncState(deadline: Long, active: AtomicBoolean, receive: (JSONObject) -> Unit) {
            send(1,deadline) { code,data -> if (active.get()) {
                try { check(code==1); val raw=requireNotNull(data.getString("state"));check(raw.toByteArray().size<=4096);receive(JSONObject(raw)) }
                catch (failure: Throwable) { receive(JSONObject().put("status","unavailable").put("errorType",failure.javaClass.simpleName)) }
            } }
        }
        fun state(): JSONObject { val raw=requireNotNull(command(1).getString("state"));check(raw.toByteArray().size<=4096);return JSONObject(raw).also { check(it.getString("status")=="observed") } }
        fun clipboard(code: Int): JSONObject {
            check(code in 4..6)
            val raw = requireNotNull(command(code).getString("state")); check(raw.toByteArray().size <= 4096)
            return JSONObject(raw).also { check(it.getString("status") == "observed") }
        }
        private fun awaitState(test: (JSONObject)->Boolean): JSONObject {
            val end=SystemClock.elapsedRealtime()+35_000
            do { val value=state();if(test(value))return value;Thread.sleep(100) } while(SystemClock.elapsedRealtime()<end)
            error("Native readiness deadline")
        }
        fun awaitReady(ime: Boolean)=awaitState { it.getInt("windowId")>=0 && it.getBoolean("attached") && it.getBoolean("shown") && it.getBoolean("windowFocus") && (!ime || it.getBoolean("imeKnown")&&it.getBoolean("imeVisible")) }
        fun awaitIme(visible: Boolean)=awaitState { it.getBoolean("imeKnown") && it.getBoolean("imeVisible")==visible }
        fun awaitValue(value: String)=awaitState { it.getString("value")==value }
        fun hide() { command(2) }
        fun close() {
            if (!launched) return
            val out=command(3)
            for(key in listOf("destroyed","detached","cleared","superDone")) { cleanup.put(key,out.getBoolean(key));check(out.getBoolean(key)) }
            check(!out.containsKey("errorType"))
        }
        fun fieldAction(auto: UiAutomation, window: Int, focused: Boolean) {
            var candidate: AccessibilityNodeInfo?=null;var count=0;var visited=0;val end=SystemClock.elapsedRealtime()+12_000
            fun visit(node: AccessibilityNodeInfo,depth: Int) {
                check(SystemClock.elapsedRealtime()<end && depth<=32 && ++visited<=256 && node.windowId==window)
                if(node.packageName?.toString()==inst.context.packageName && node.className?.toString()=="android.widget.EditText" &&
                    node.contentDescription?.toString()==NativeClipboardControlActivity.LABEL && node.isEditable && node.isVisibleToUser && node.isEnabled && (!focused||node.isFocused) && node.actionList.any { it.id==16 }) {
                    count++;if(candidate==null)candidate=AccessibilityNodeInfo.obtain(node)
                }
                for(i in 0 until node.childCount) { val child=requireNotNull(node.getChild(i));try{visit(child,depth+1)}finally{child.recycle()} }
            }
            val windows=auto.windows
            try { check(windows.size<=16);val w=windows.filter { it.id==window && it.type==AccessibilityWindowInfo.TYPE_APPLICATION }.single()
                val root=requireNotNull(w.root);try{visit(root,0)}finally{root.recycle()}
                check(count==1);check(requireNotNull(candidate).performAction(16)) { "Native single field click refused" }
            } finally { candidate?.recycle(); windows.forEach { it.recycle() } }
        }
    }
}

/** Failure-only witness; no serviceInfo/listener changes, JS, focus, refresh or actions. */
internal object ClipboardSetupFailureObservation {
    private const val BUDGET_MS = 2_000L
    private const val MAX_NODES = 64
    private const val MAX_DEPTH = 16
    private const val MAX_WINDOWS = 8
    private const val RECEIPT_BYTES = 48 * 1024
    private val busy = AtomicBoolean(false) // A timed-out worker poisons this process; never reused.
    private val outcome = AtomicReference("notInvoked")

    fun summary(): JSONObject = JSONObject().put("schema", 1).put("status", outcome.get())
        .put("invoked", outcome.get() != "notInvoked").put("inFlight", busy.get()).put("uncertainWork", busy.get())

    fun assertQuiescent() { check(!busy.get()) { "Setup witness work uncertain" } }

    internal fun rethrow(primary: Throwable, observe: () -> Unit): Nothing {
        try { observe() } catch (extra: Throwable) { if (extra !== primary) primary.addSuppressed(extra) }
        throw primary
    }

    internal fun treeComplete(retrieve: Boolean?, truncated: Boolean, missingChildren: Int,
        nullRoots: Int, windows: Int, queryFailed: Boolean): Boolean {
        return retrieve == true && !truncated && missingChildren == 0 && nullRoots == 0 && windows > 0 && !queryFailed
    }

    /** Only immutable serialized snapshots cross threads. Expired/late publications are ignored. */
    internal class WitnessState(private val deadline: Long) {
        internal data class Snapshot(val native: String?, val tree: String?,
            val nativeDone: Boolean, val treeDone: Boolean)
        private var state = Snapshot(null, null, false, false)
        private var frozen: Snapshot? = null
        @Synchronized fun active(now: Long) = frozen == null && now < deadline
        @Synchronized fun publish(native: Boolean, value: String, done: Boolean, now: Long) {
            if (!active(now)) return
            state = if (native) state.copy(native = value, nativeDone = done)
                else state.copy(tree = value, treeDone = done)
        }
        @Synchronized fun freeze(): Snapshot = frozen ?: state.also { frozen = it }
    }

    @Suppress("DEPRECATION")
    fun record(inst: Instrumentation, automation: () -> UiAutomation,
        scenario: ActivityScenario<BotServiceActivity>?, expected: Class<out WebView>, switchLabel: String) {
        val args = InstrumentationRegistry.getArguments()
        val selector = args.getString("class")
        val host = when (selector) {
            GboardClipboardHostComparisonDeviceTest::class.java.name + "#productFocusedClipboardPaste" -> "product"
            GboardClipboardHostComparisonDeviceTest::class.java.name + "#platformFocusedClipboardPaste" -> "platform"
            else -> return // Historical methods/other fixtures have no new observer.
        }
        val started = SystemClock.elapsedRealtime()
        outcome.set("started")
        val receipt = JSONObject().put("schema", 1).put("method", selector).put("host", host)
            .put("classificationRevision", 1)
            .put("diagnosticOnly", true).put("originalFailureRetained", true).put("readinessRecovered", false)
            .put("readMode", "accessibility_snapshot_no_cache_clear").put("nonAtomic", true)
            .put("priorTitleGatePassed", true).put("currentDomQueried", false)
            .put("startedElapsedMs", started).put("budgetMs", BUDGET_MS)
            .put("maxNodes", MAX_NODES).put("maxDepth", MAX_DEPTH).put("maxWindows", MAX_WINDOWS)
            .put("nativeMaxNodes", 256).put("nativeMaxDepth", 24).put("receiptCapBytes", RECEIPT_BYTES)
            .put("status", "unavailable").put("complete", false).put("inFlight", false)
        try {
            check(BuildConfig.DEBUG && BuildConfig.PLAY_EDITION && Build.VERSION.SDK_INT == 35)
            check(Build.HARDWARE in setOf("ranchu", "goldfish"))
            check(inst.targetContext.packageName == "io.woowtech.assistant.dev")
            check(inst.context.packageName == inst.targetContext.packageName + ".test")
            check(args.getString("gboardProbeFreshEmulator") == "true" && args.getString("focusedClipboardPaste") == "true")
            check(args.getString("observeClipboardEnable") == "true" && args.getString("clipboardHost") == host)
            check(args.getString("expectedProductWebView") == if (host == "platform") "platform" else "preserving")
            check(BotServiceActivity.debugWebFixture != null)
            check(busy.compareAndSet(false, true)) { "Previous setup witness still uncertain" }
            val state = WitnessState(started + BUDGET_MS)
            val done = CountDownLatch(2)
            fun active() = state.active(SystemClock.elapsedRealtime())
            fun publish(native: Boolean, value: JSONObject, finished: Boolean = false) {
                state.publish(native, value.toString(), finished, SystemClock.elapsedRealtime())
            }
            fun launch(native: Boolean, read: (JSONObject) -> Unit) {
                Thread({
                    val sample = JSONObject().put("status", "incomplete").put("complete", false)
                        .put("startedElapsedMs", SystemClock.elapsedRealtime()).put("truncated", false)
                    try { if (active()) read(sample) }
                    catch (failure: Throwable) {
                        sample.put("status", if (active()) "unavailable" else "timeout")
                            .put("complete", false).put("errorType", failure.javaClass.simpleName.take(80))
                    } finally {
                        sample.put("returnedElapsedMs", SystemClock.elapsedRealtime())
                        try { publish(native, sample, true) } finally { done.countDown() }
                    }
                }, if (native) "clipboard-setup-native" else "clipboard-setup-ax").apply { isDaemon = true }.start()
            }
            launch(true) { sample ->
                // onActivity is used from this worker, never blocking the instrumentation deadline.
                // Catch inside the callback as well: diagnostics cannot throw onto the app main thread.
                requireNotNull(scenario).onActivity { activity ->
                    if (active()) try {
                        val root = activity.window.decorView
                        sample.put("sampleElapsedMs", SystemClock.elapsedRealtime())
                            .put("runtimeActivityClass", activity.javaClass.name.take(160))
                            .put("lifecycle", activity.lifecycle.currentState.name)
                            .put("expectedLabelResourceMatches", activity.getString(com.wangzan101.mika.R.string.bot_services_switch) == switchLabel)
                            .put("root", nativeMetadata(root))
                        publish(true, sample)
                        var count = 0
                        var webCount = 0
                        fun visit(view: View, depth: Int) {
                            check(active()) { "Deadline" }
                            if (count >= 256 || depth > 24) {
                                sample.put("truncated", true); error("Native limit")
                            }
                            count++
                            if (view is WebView) {
                                webCount++
                                if (webCount == 1) sample.put("web", nativeMetadata(view))
                                    .put("runtimeHostClass", view.javaClass.name.take(160))
                                    .put("expectedHostClassMatches", view.javaClass == expected)
                            }
                            if (view is ViewGroup) for (i in 0 until view.childCount) visit(view.getChildAt(i), depth + 1)
                        }
                        try { visit(root, 0) } finally { sample.put("visitedNodes", count).put("webViewCount", webCount) }
                        if (webCount != 1) sample.put("runtimeHostClass", JSONObject.NULL)
                            .put("expectedHostClassMatches", JSONObject.NULL)
                        sample.put("status", "observed").put("complete", true)
                    } catch (failure: Throwable) {
                        sample.put("status", if (active()) "unavailable" else "timeout")
                            .put("complete", false).put("errorType", failure.javaClass.simpleName.take(80))
                    }
                }
            }
            launch(false) { sample ->
                check(active())
                val auto = automation()
                val nodes = JSONArray(); val windows = JSONArray()
                sample.put("nodes", nodes).put("windows", windows).put("missingChildren", 0)
                    .put("nullRoots", 0).put("visitedNodes", 0).put("phase", "service_info")
                publish(false, sample)
                val flags = auto.serviceInfo?.flags
                val retrieve = flags?.let {
                    it and android.accessibilityservice.AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS != 0
                }
                sample.put("serviceInfoFlags", flags ?: JSONObject.NULL)
                    .put("retrieveInteractiveWindows", retrieve ?: JSONObject.NULL)
                    .put("windowEnumerationStatus", if (retrieve == true) "pending" else if (retrieve == false) "not_enabled" else "unknown")
                var visited = 0
                var childReads = 0
                fun checkpoint() { check(active()) { "Deadline" } }
                fun visit(node: AccessibilityNodeInfo, depth: Int, parent: Int, origin: Int) {
                    checkpoint()
                    if (visited >= MAX_NODES || depth > MAX_DEPTH) {
                        sample.put("truncated", true); error("Tree limit")
                    }
                    val index = visited++
                    val packageName = node.packageName
                    val bucket = packageBucket(packageName)
                    val children = node.childCount
                    val className = node.className?.toString()
                    if ((className?.length ?: 0) > 160) { sample.put("truncated", true); error("Class limit") }
                    nodes.put(JSONObject().put("index", index).put("parent", parent).put("depth", depth)
                        .put("sampleElapsedMs", SystemClock.elapsedRealtime())
                        .put("originWindow", origin).put("package", bucket).put("class", className ?: JSONObject.NULL)
                        .put("systemPackage", systemPackage(packageName))
                        .put("resourceClassification", resourceClassification(node.viewIdResourceName))
                        .put("windowId", node.windowId).put("visible", node.isVisibleToUser).put("childCount", children)
                        // No arbitrary text is serialized; foreign package text is never read.
                        .put("switchLabelMatches", if (bucket == "host") switchMatches(node, switchLabel) else JSONObject.NULL))
                    sample.put("visitedNodes", visited)
                    publish(false, sample)
                    for (i in 0 until children) {
                        checkpoint()
                        if (childReads >= MAX_NODES) { sample.put("truncated", true); error("Child read limit") }
                        childReads++; sample.put("childReads", childReads)
                        val child = node.getChild(i)
                        if (child == null) sample.put("missingChildren", sample.getInt("missingChildren") + 1)
                        else try { visit(child, depth + 1, index, origin) } finally { child.recycle() }
                    }
                }
                checkpoint(); sample.put("phase", "active_root"); publish(false, sample)
                var queryFailed = false
                val root = try { auto.rootInActiveWindow } catch (failure: Throwable) {
                    queryFailed = true
                    sample.put("activeRootErrorType", failure.javaClass.simpleName.take(80)); null
                }
                sample.put("activeRootPresent", if (queryFailed) JSONObject.NULL else root != null)
                    .put("activeRootWindowId", root?.windowId ?: JSONObject.NULL)
                    .put("activeRootSampleElapsedMs", SystemClock.elapsedRealtime())
                var allWindows: List<AccessibilityWindowInfo> = emptyList()
                try {
                    checkpoint(); sample.put("phase", "windows"); publish(false, sample)
                    try { allWindows = auto.windows } catch (failure: Throwable) {
                        queryFailed = true
                        sample.put("windowEnumerationStatus", "unavailable")
                            .put("windowsErrorType", failure.javaClass.simpleName.take(80))
                    }
                    sample.put("reportedWindowCount", allWindows.size)
                    if (retrieve == true && !sample.has("windowsErrorType"))
                        sample.put("windowEnumerationStatus", if (allWindows.isEmpty()) "empty_observation" else "observed")
                    if (allWindows.size > MAX_WINDOWS) sample.put("truncated", true)
                    // Window identities survive even if subsequent traversal reaches its cap.
                    for (window in allWindows.take(MAX_WINDOWS)) {
                        checkpoint()
                        val item = JSONObject().put("id", window.id).put("type", window.type)
                            .put("sampleElapsedMs", SystemClock.elapsedRealtime())
                            .put("active", window.isActive).put("focused", window.isFocused)
                        windows.put(item)
                    }
                    checkpoint(); sample.put("phase", "active_root_traversal"); publish(false, sample)
                    if (root == null) sample.put("nullRoots", 1) else visit(root, 0, -1, -1)
                    sample.put("activeRootTraversalComplete", root != null && sample.getInt("missingChildren") == 0)
                    for ((index, window) in allWindows.take(MAX_WINDOWS).withIndex()) {
                        checkpoint(); sample.put("phase", "window_root"); publish(false, sample)
                        val item = windows.getJSONObject(index)
                        val windowRoot = window.root
                        try {
                            item.put("rootPresent", windowRoot != null)
                            if (windowRoot == null) sample.put("nullRoots", sample.getInt("nullRoots") + 1)
                            else {
                                val packageName = windowRoot.packageName
                                item.put("rootPackage", packageBucket(packageName)).put("rootSystemPackage", systemPackage(packageName))
                                visit(windowRoot, 0, -1, window.id)
                            }
                        } finally { windowRoot?.recycle() }
                    }
                } finally {
                    try { root?.recycle() } finally { allWindows.forEach { it.recycle() } }
                }
                val complete = treeComplete(retrieve, sample.getBoolean("truncated"), sample.getInt("missingChildren"),
                    sample.getInt("nullRoots"), allWindows.size, queryFailed)
                sample.put("phase", "returned").put("status", if (complete) "observed" else "incomplete").put("complete", complete)
            }
            done.await((started + BUDGET_MS - SystemClock.elapsedRealtime()).coerceAtLeast(0), TimeUnit.MILLISECONDS)
            val snapshot = state.freeze()
            val finished = done.count == 0L && snapshot.nativeDone && snapshot.treeDone
            if (finished) busy.set(false) // Never clear poison on a late worker return.
            val native = snapshot.native?.let(::JSONObject)
            val tree = snapshot.tree?.let(::JSONObject)
            val complete = finished && native?.optBoolean("complete") == true && tree?.optBoolean("complete") == true
            receipt.put("native", native ?: JSONObject.NULL).put("automation", tree ?: JSONObject.NULL)
                .put("complete", complete).put("inFlight", !finished).put("uncertainWork", !finished)
                .put("status", if (!finished) "timeout" else if (complete) "observed" else "incomplete")
        } catch (failure: Throwable) {
            receipt.put("errorType", failure.javaClass.simpleName.take(80)).put("inFlight", busy.get())
                .put("uncertainWork", busy.get()).put("complete", false)
        }
        receipt.put("returnedElapsedMs", SystemClock.elapsedRealtime())
        if (receipt.toString().toByteArray(Charsets.UTF_8).size > RECEIPT_BYTES) {
            receipt.remove("native"); receipt.remove("automation")
            receipt.put("status", "receipt_limit").put("complete", false).put("truncated", true)
        }
        outcome.set(receipt.getString("status"))
        inst.sendStatus(2, Bundle().apply { putString("gboard_clipboard_setup_failure", receipt.toString()) })
    }

    @Suppress("DEPRECATION")
    private fun nativeMetadata(view: View): JSONObject {
        val node = AccessibilityNodeInfo.obtain(view) // Public native window identity; no provider/root lookup.
        val window = try { node.windowId } finally { node.recycle() }
        return JSONObject().put("class", view.javaClass.name.take(160)).put("windowId", window)
            .put("attached", view.isAttachedToWindow).put("shown", view.isShown)
            .put("windowFocus", view.hasWindowFocus()).put("viewFocus", view.hasFocus())
            .put("width", view.width).put("height", view.height)
    }

    private fun packageBucket(value: CharSequence?): String = when (value?.toString()) {
        "io.woowtech.assistant.dev" -> "host"
        "com.google.android.inputmethod.latin" -> "keyboard"
        "com.google.android.marvin.talkback" -> "talkback"
        null -> "unknown"
        else -> "other"
    }

    /** Additive classification: keep legacy package buckets and never serialize arbitrary input. */
    internal fun systemPackage(value: CharSequence?): String {
        if (value == null) return "unknown"
        if (value.length > 160) return "oversize"
        return when (value.toString()) {
            "android" -> "android"
            "com.android.systemui" -> "systemui"
            "com.android.permissioncontroller", "com.google.android.permissioncontroller" -> "permission_controller"
            else -> "other"
        }
    }

    /** Android 15 source markers only, not a runtime dialog identification or permission to act. */
    internal fun resourceClassification(value: String?): JSONObject {
        val status = when {
            value.isNullOrEmpty() -> "missing"
            value.length > 160 -> "oversize"
            else -> "observed"
        }
        // The only retained values are enum literals and exact-match booleans. No prefix/substring matching.
        val id = if (status == "observed") value else null
        return JSONObject().put("status", status)
            .put("anrWait", id == "android:id/aerr_wait")
            .put("anrClose", id == "android:id/aerr_close")
            .put("anrReport", id == "android:id/aerr_report")
            .put("permissionAllow", id == "com.android.permissioncontroller:id/permission_allow_button" ||
                id == "com.google.android.permissioncontroller:id/permission_allow_button")
            .put("permissionDeny", id == "com.android.permissioncontroller:id/permission_deny_button" ||
                id == "com.google.android.permissioncontroller:id/permission_deny_button")
    }

    @Suppress("DEPRECATION")
    private fun switchMatches(node: AccessibilityNodeInfo, label: String): Boolean {
        if (WebFocusNodeLabels.ownLabel(node, label)) return true
        val linked = node.labeledBy ?: return false
        return try { packageBucket(linked.packageName) == "host" && WebFocusNodeLabels.ownLabel(linked, label) }
        finally { linked.recycle() }
    }
}
