package com.wangzan101.mika.woowbot

import android.app.UiAutomation
import android.content.ComponentName
import android.content.Intent
import android.os.*
import android.provider.Settings
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import android.webkit.WebView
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
        val observation = GboardEnableObservation(host)
        val result = JSONObject().put("schema", if (webHost) 2 else 1).put("host", host).put("method", method)
            .put("productAcceptance", false).put("diagnosticOnly", true)
            .put("manualConnections", 0).put("actionRetries", 0)
        if (refreshArm != null) result.put("refreshComparison", refreshArm.receipt())
        if (identity) result.put("focusIdentityRevision", 1)
        if (focusedPaste) result.put("focusedPasteRevision", 1)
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
