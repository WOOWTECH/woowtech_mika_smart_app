package com.wangzan101.mika.woowbot

import android.app.Activity
import android.app.Application
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.accessibility.AccessibilityWindowInfo
import android.webkit.WebView
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import org.json.JSONObject
import org.json.JSONTokener
import org.junit.AfterClass
import org.junit.BeforeClass
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** One arm per fresh AVD/process. Idle hosts never activate an editable or create an IC.
 * This varies host/profile history, not only elapsed time. Boundary IME samples do not
 * prove absence of internal IME callbacks, and registry absence is not profile deletion.
 */
@RunWith(AndroidJUnit4::class)
class BotWebHostLifecycleDeviceTest {
    @Test fun coldTextareaActionFocus() = runArm("cold", 0)
    @Test fun textareaActionFocusAfterTwelveIdleHosts() = runArm("idle12", 12)
    @Test fun textareaActionFocusAfterTwelveSameProfileHosts() = runArm("reuse12", 12)
    @Test fun textareaActionFocusAfterTwelveNativeHosts() = runArm("native12", 12)
    @Test fun textareaAfterTwelveHostsWithNativeFocusSham() = runArm("focus-sham", 12)
    @Test fun textareaAfterTwelveHostsWithNativeFocusRequest() = runArm("focus-request", 12)
    @Test fun textareaAfterTwelveHostsWithTitleSham() = runArm("title-sham", 12)
    @Test fun textareaAfterTwelveHostsWithTitleUpdate() = runArm("title-update", 12)

    private fun runArm(arm: String, idleCount: Int) {
        val inst = InstrumentationRegistry.getInstrumentation()
        val method = when (arm) {
            "cold" -> "coldTextareaActionFocus"
            "idle12" -> "textareaActionFocusAfterTwelveIdleHosts"
            "reuse12" -> "textareaActionFocusAfterTwelveSameProfileHosts"
            "native12" -> "textareaActionFocusAfterTwelveNativeHosts"
            "focus-sham" -> "textareaAfterTwelveHostsWithNativeFocusSham"
            "focus-request" -> "textareaAfterTwelveHostsWithNativeFocusRequest"
            "title-sham" -> "textareaAfterTwelveHostsWithTitleSham"
            "title-update" -> "textareaAfterTwelveHostsWithTitleUpdate"
            else -> error("Unknown lifecycle arm")
        }
        val nativeArm = arm == "native12"
        val focusProbe = when (arm) {
            "focus-sham" -> FailedEditableNativeFocusProbe(FailedEditableNativeFocusProbe.Arm.SHAM)
            "focus-request" -> FailedEditableNativeFocusProbe(FailedEditableNativeFocusProbe.Arm.REQUEST_FOCUS)
            else -> null
        }
        if (focusProbe != null) check(InstrumentationRegistry.getArguments()
            .getString("enableFailedEditableNativeFocusProbe") == "true")
        val titleProbe = when (arm) {
            "title-sham" -> FailedEditableTitleProbe(FailedEditableTitleProbe.Arm.SHAM, 0, 0)
            "title-update" -> FailedEditableTitleProbe(FailedEditableTitleProbe.Arm.TITLE_ONLY, 0, 0)
            else -> null
        }
        if (titleProbe != null) check(InstrumentationRegistry.getArguments()
            .getString("enableFailedEditableTitleProbe") == "true")
        val reuse = arm == "reuse12" || nativeArm || focusProbe != null || titleProbe != null
        val schema = if (nativeArm) 3 else 2
        val profileMode = if (reuse) "reuse" else "fresh"
        check(InstrumentationRegistry.getArguments().getString("class") == javaClass.name + "#" + method)
        val registry = BotServices.registry(inst.targetContext)
        val baseline = registry.state.value.services.toList()
        val baselineIds = baseline.map { it.id }.toSet()
        val seenProfiles = mutableSetOf<String>()
        val seenServices = mutableSetOf<String>()
        var borrowed: BotService? = null
        var outerCleanupPassed = true
        var borrowedRemoved = false
        var outerRegistryRestored = false
        var disableAttempts = 0
        var enableAttempts = 0
        var idlePassed = 0
        var attempted = 0
        var targetInvoked = false
        var targetStatus = "not_run"
        var primary: Throwable? = null
        try {
            if (reuse) borrowed = registry.add("IME fixture", "https://web-entry-fixture.invalid")
            if (nativeArm) {
                val service = checkNotNull(borrowed)
                disableAttempts++
                registry.setEnabled(service.id, false)
                check(registry.find(service.id) == service.copy(enabled = false))
                borrowed = service.copy(enabled = false)
            }
            var cycleBaseline = registry.state.value.services.toList()
            for (index in 0..idleCount) {
                attempted++
                val target = index == idleCount
                val nativePredecessor = nativeArm && !target
                val fixture = if (nativePredecessor) null else BotWebImeAccessibilityDeviceTest().apply {
                    automationFlags = ReaderLikeServiceFixture.AUTOMATION_FLAGS
                    expectedWebViewClass = BotInputPreservingWebView::class.java
                    borrowedSyntheticServiceIdForLifecycle = borrowed?.id
                    if (target && focusProbe != null) readinessFailureProbe = { auto, web, label ->
                        focusProbe.recordAfterFailure(auto, web, label)
                    }
                    if (target && titleProbe != null) readinessFailureProbe = { auto, web, label ->
                        titleProbe.recordAfterFailure(auto, web, label)
                    }
                }
                var nativeScenario: ActivityScenario<BotServiceActivity>? = null
                val observer = HostObserver(nativePredecessor)
                val record = JSONObject().put("schema", schema).put("arm", arm).put("index", index)
                    .put("profileMode", profileMode).put("borrowedService", reuse)
                    .put("profileIdentityVerified", false).put("cycleBaselineIncludesBorrowed", reuse)
                    .put("kind", if (target) "target" else "idle_host")
                    .put("manualConnections", 0).put("inputInjection", false)
                    .put("targetInvoked", false).put("setupPassed", false).put("freshProfile", false)
                    .put("registryRestored", false).put("callbacksRemoved", false)
                if (nativeArm) record.put("hostKind", if (nativePredecessor) "native_only" else "webview")
                    .put("serviceEnabled", false).put("nativeScenarioResumed", false)
                val started = SystemClock.elapsedRealtime()
                var phase = "reader_admission"
                var failure: Throwable? = null
                var cleanupPassed = true
                try {
                    binding.beforeMethod()
                    check(registry.state.value.services == cycleBaseline)
                    if (nativeArm && target) {
                        phase = "enable_target_service"
                        val service = checkNotNull(borrowed)
                        check(!service.enabled && enableAttempts == 0 && idlePassed == 12)
                        enableAttempts++
                        registry.setEnabled(service.id, true)
                        val enabled = service.copy(enabled = true)
                        check(registry.find(service.id) == enabled)
                        borrowed = enabled
                        cycleBaseline = cycleBaseline.map { if (it.id == service.id) enabled else it }
                        fixture!!.borrowedSyntheticServiceIdForLifecycle = enabled.id
                    }
                    check(BotServiceActivity.debugInitialNavigationForFixture == null)
                    check(BotServiceActivity.debugWebFixture == null)
                    phase = "observer_registration"
                    observer.register()
                    phase = "host_setup"
                    if (nativePredecessor) {
                        check(checkNotNull(borrowed).enabled.not())
                        nativeScenario = ActivityScenario.launch(BotServiceActivity.intent(inst.targetContext, borrowed!!.id))
                        check(nativeScenario!!.state == Lifecycle.State.RESUMED)
                        record.put("nativeScenarioResumed", true)
                    } else {
                        fixture!!.setUp()
                        fixture.requireExpectedHost()
                    }
                    val added = registry.state.value.services.filter { it.id !in baselineIds }
                    check(added.size == 1)
                    val service = added.single()
                    val newProfile = seenProfiles.add(service.profileName)
                    val newService = seenServices.add(service.id)
                    if (reuse) {
                        check(service == borrowed && newProfile == (index == 0) && newService == (index == 0))
                        check(service.profileName !in registry.state.value.retiredProfiles)
                    } else check(newProfile && newService) { "Fresh service/profile required" }
                    record.put("freshProfile", newProfile).put("profileIdentityVerified", true)
                        .put("profileOrdinal", if (reuse) 0 else index)
                        .put("uniqueProfiles", seenProfiles.size).put("uniqueServices", seenServices.size)
                    if (nativeArm) {
                        check(service.enabled == target)
                        record.put("serviceEnabled", service.enabled)
                    }
                    if (nativePredecessor) observer.captureNativeHost() else observer.captureWebView()
                    phase = "idle_admission"
                    observer.boundary().also {
                        record.put("before", it)
                        if (nativePredecessor) requireNativeIdle(it) else requireIdle(it)
                    }
                    binding.service.assertVisible("host-lifecycle-ready")
                    record.put("setupPassed", true)
                    if (target) {
                        phase = "original_target"
                        check(!targetInvoked)
                        targetInvoked = true
                        record.put("targetInvoked", true)
                        try {
                            // Original readiness wait, action, assertions and failure probes; no retry.
                            fixture!!.contrastTextareaActionFocus()
                            targetStatus = "passed"
                        } catch (error: Throwable) {
                            targetStatus = if (error is AssertionError) "failed" else "error"
                            throw error
                        }
                    } else {
                        phase = "idle_before_close"
                        observer.boundary().also {
                            record.put("beforeClose", it)
                            if (nativePredecessor) requireNativeIdle(it) else requireIdle(it)
                        }
                    }
                } catch (error: Throwable) { failure = error }
                finally {
                    // Each step is attempted, even after partial setup or failed Activity.close().
                    try {
                        binding.afterMethod(
                            "native focus probe quiescent" to { if (target) focusProbe?.assertQuiescent() },
                            "title probe quiescent" to { if (target) titleProbe?.assertQuiescent() },
                            "close fixture" to {
                                if (nativePredecessor) nativeScenario?.close() else fixture!!.tearDown()
                            },
                            "registry baseline" to {
                                check(registry.state.value.services == cycleBaseline)
                                borrowed?.let { check(registry.find(it.id) == it) }
                                record.put("registryRestored", true)
                            },
                            "fixture globals cleared" to {
                                check(BotServiceActivity.debugWebFixture == null &&
                                    !BotServiceActivity.debugUsePlatformWebViewForFixture &&
                                    BotServiceActivity.debugInitialNavigationForFixture == null)
                            },
                            "destroy and detach callbacks" to { observer.requireClosed() },
                            "unregister observers" to {
                                observer.close()
                                record.put("callbacksRemoved", true)
                            },
                        )
                    } catch (error: Throwable) {
                        cleanupPassed = false
                        record.put("cleanupFailureType", error.javaClass.simpleName)
                        if (failure == null) failure = error else if (failure !== error) failure!!.addSuppressed(error)
                    }
                    record.put("phase", phase).put("cleanupPassed", cleanupPassed)
                        .put("passed", failure == null).put("targetStatus", if (target) targetStatus else "not_run")
                        .put("lifecycle", observer.snapshot())
                        .put("elapsedMs", SystemClock.elapsedRealtime() - started)
                    failure?.let { record.put("failureType", it.javaClass.simpleName) }
                    try { emit("host_lifecycle_cycle", record) }
                    catch (error: Throwable) {
                        if (failure == null) failure = error else if (failure !== error) failure!!.addSuppressed(error)
                    }
                }
                failure?.let { throw it } // No next host after any admission/cleanup/receipt failure.
                if (!target) idlePassed++
            }
        } catch (error: Throwable) { primary = error }
        finally {
            // The outer owner removes its entry even after partial setup/failed close. All
            // checks run independently; registry absence never attests profile deletion.
            fun cleanup(action: () -> Unit) {
                try { action() } catch (error: Throwable) {
                    outerCleanupPassed = false
                    if (primary == null) primary = error else if (primary !== error) primary!!.addSuppressed(error)
                }
            }
            borrowed?.let { service ->
                cleanup { registry.remove(service.id) }
                cleanup { check(registry.find(service.id) == null); borrowedRemoved = true }
            }
            cleanup { check(registry.state.value.services == baseline); outerRegistryRestored = true }
            val summary = JSONObject().put("schema", schema).put("arm", arm).put("plannedIdleHosts", idleCount)
                .put("profileMode", profileMode).put("uniqueProfiles", seenProfiles.size)
                .put("uniqueServices", seenServices.size).put("borrowedServiceRemoved", borrowedRemoved)
                .put("outerRegistryRestored", outerRegistryRestored).put("outerCleanupPassed", outerCleanupPassed)
                .put("attemptedCycles", attempted).put("idleHostsPassed", idlePassed)
                .put("allPredecessorsPassed", idlePassed == idleCount).put("targetInvoked", targetInvoked)
                .put("targetStatus", targetStatus).put("passed", primary == null)
                .put("originalTarget", "contrastTextareaActionFocus").put("failureRecovery", false)
                .put("profileDeletionVerified", false).put("internalImeCallbacksObserved", false)
                .put("originalJUnitTimingReproduced", false)
            if (nativeArm) summary.put("nativeOnlyPredecessors", idlePassed)
                .put("disableAttempts", disableAttempts).put("enableAttempts", enableAttempts)
                .put("providerUninitializedProven", false)
            focusProbe?.let { summary.put("nativeFocusProbe", it.summary()) }
            titleProbe?.let { summary.put("titleProbe", it.summary()) }
            primary?.let { summary.put("failureType", it.javaClass.simpleName) }
            try { emit("host_lifecycle_summary", summary) }
            catch (error: Throwable) {
                if (primary == null) primary = error else if (primary !== error) primary!!.addSuppressed(error)
            }
        }
        primary?.let { throw it }
    }

    private fun requireIdle(value: JSONObject) {
        check(value.getBoolean("attached") && value.getBoolean("shown") && value.getBoolean("windowFocus"))
        check(!value.getBoolean("imeVisible") && value.getInt("imeWindows") == 0) { "Unexpected visible IME in idle boundary" }
        val dom = value.getJSONObject("dom")
        check(dom.getBoolean("synthetic") && dom.getBoolean("bodyActive") && dom.getBoolean("emptyFields"))
        check(listOf("events", "focusEvents", "submits", "buttons").all { dom.getInt(it) == 0 })
    }

    private fun requireNativeIdle(value: JSONObject) {
        check(value.getBoolean("attached") && value.getBoolean("shown") && value.getBoolean("windowFocus"))
        check(!value.getBoolean("imeVisible") && value.getInt("imeWindows") == 0)
        check(value.getString("scope") == "native_decor" && !value.getBoolean("domObserved") && !value.has("dom"))
        check(value.getInt("webViewCount") == 0 && value.getInt("nativeNodes") > 1 &&
            value.getInt("composeViews") == 1)
    }

    /** Public callbacks only. Install before launch; capture the already-attached WebView
     * after setup, then require its real detach callback before unregistering in finally.
     */
    private class HostObserver(private val nativeOnly: Boolean = false) : Application.ActivityLifecycleCallbacks, View.OnAttachStateChangeListener {
        private val inst = InstrumentationRegistry.getInstrumentation()
        private val app = inst.targetContext.applicationContext as Application
        private val handler = Handler(Looper.getMainLooper())
        private val observing = AtomicBoolean(true)
        private var activity: Activity? = null
        private var web: WebView? = null
        private var observedView: View? = null
        private var registered = false
        @Volatile private var created = 0
        @Volatile private var destroyed = 0
        @Volatile private var detached = 0
        @Volatile private var reattached = 0
        @Volatile private var unexpectedActivities = 0
        @Volatile private var attachedAtCapture = false
        @Volatile private var savedInstanceStateNull = false
        private var nativeAfterCloseWebViews = -1
        private var nativeDetachedVerified = false
        private val closed = CountDownLatch(1)

        private fun main(cleanup: Boolean = false, action: () -> Unit) {
            val pending = AtomicBoolean(true)
            val error = AtomicReference<Throwable?>()
            val done = CountDownLatch(1)
            val task = Runnable {
                if (pending.compareAndSet(true, false)) {
                    try { action() } catch (failure: Throwable) { error.set(failure) }
                    finally { done.countDown() }
                }
            }
            check(handler.post(task))
            if (!done.await(3, TimeUnit.SECONDS)) {
                // Cleanup remains queued if main is blocked; this timeout still fails the arm.
                if (!cleanup && pending.compareAndSet(true, false)) handler.removeCallbacks(task)
                throw AssertionError("Lifecycle main-thread observation timed out")
            }
            error.get()?.let { throw it }
        }

        fun register() = main { registered = true; app.registerActivityLifecycleCallbacks(this) }

        fun captureWebView() = main {
            check(!nativeOnly)
            check(created == 1 && unexpectedActivities == 0 && destroyed == 0 && savedInstanceStateNull)
            var count = 0
            val found = mutableListOf<WebView>()
            fun visit(view: View, depth: Int) {
                check(++count <= 256 && depth <= 32) { "Native view observation truncated" }
                if (view is WebView) found += view
                if (view is ViewGroup) for (i in 0 until view.childCount) visit(view.getChildAt(i), depth + 1)
            }
            visit(checkNotNull(activity).window.decorView, 0)
            check(found.size == 1 && found.single().javaClass == BotInputPreservingWebView::class.java)
            web = found.single()
            attachedAtCapture = web!!.isAttachedToWindow
            check(attachedAtCapture)
            observedView = web
            observedView!!.addOnAttachStateChangeListener(this)
        }

        // Full public native hierarchy only. Zero instances at these observations
        // does not mean supportsIsolation()/WebView provider initialization never ran.
        private fun nativeTree(root: View): JSONObject {
            var nodes = 0
            var webViews = 0
            var composeViews = 0
            fun visit(view: View, depth: Int) {
                check(++nodes <= 256 && depth <= 32) { "Native tree observation truncated" }
                if (view is WebView) webViews++
                if (view.javaClass.name == "androidx.compose.ui.platform.ComposeView") composeViews++
                if (view is ViewGroup) for (i in 0 until view.childCount) visit(view.getChildAt(i), depth + 1)
            }
            visit(root, 0)
            return JSONObject().put("nativeNodes", nodes).put("webViewCount", webViews).put("composeViews", composeViews)
        }

        fun captureNativeHost() {
            check(nativeOnly)
            val deadline = SystemClock.elapsedRealtime() + 3_000
            while (SystemClock.elapsedRealtime() < deadline) {
                var ready = false
                main {
                    check(created == 1 && unexpectedActivities == 0 && destroyed == 0 && savedInstanceStateNull)
                    val decor = checkNotNull(activity).window.decorView
                    val tree = nativeTree(decor)
                    check(tree.getInt("webViewCount") == 0 && tree.getInt("composeViews") <= 1)
                    ready = tree.getInt("composeViews") == 1 && decor.width > 0 && decor.height > 0 &&
                        decor.isAttachedToWindow && decor.isShown && decor.hasWindowFocus()
                    if (ready) {
                        observedView = decor
                        attachedAtCapture = true
                        decor.addOnAttachStateChangeListener(this)
                    }
                }
                if (ready) return
                SystemClock.sleep(100)
            }
            throw AssertionError("Native-only host not attached and focused within bound")
        }

        private fun nativeBoundary(): JSONObject {
            val result = JSONObject().put("elapsedRealtimeMs", SystemClock.elapsedRealtime())
                .put("scope", "native_decor").put("domObserved", false)
            main {
                val decor = checkNotNull(observedView)
                val tree = nativeTree(decor)
                val insets = checkNotNull(decor.rootWindowInsets)
                result.put("attached", decor.isAttachedToWindow).put("shown", decor.isShown)
                    .put("windowFocus", decor.hasWindowFocus()).put("imeVisible", insets.isVisible(WindowInsets.Type.ime()))
                for (key in listOf("nativeNodes", "webViewCount", "composeViews")) result.put(key, tree.getInt(key))
            }
            return appendWindowEnvironment(result)
        }

        fun boundary(): JSONObject {
            if (nativeOnly) return nativeBoundary()
            val result = JSONObject().put("elapsedRealtimeMs", SystemClock.elapsedRealtime())
            val domResult = AtomicReference<String?>()
            val accepting = AtomicBoolean(true)
            val done = CountDownLatch(1)
            try {
                main {
                    val view = checkNotNull(web)
                    val insets = checkNotNull(view.rootWindowInsets) { "Missing IME insets" }
                    result.put("attached", view.isAttachedToWindow).put("shown", view.isShown)
                        .put("windowFocus", view.hasWindowFocus()).put("imeVisible", insets.isVisible(WindowInsets.Type.ime()))
                    // Fixed synthetic reads only; no arbitrary text/URL, mutations or focus calls.
                    view.evaluateJavascript("""(function(){
                        if(location.origin!=='https://web-entry-fixture.invalid'||document.title!=='輸入測試')
                            return JSON.stringify({synthetic:false});
                        return JSON.stringify({synthetic:true,
                        bodyActive:document.activeElement===document.body,
                        emptyFields:document.getElementById('composer').value===''&&document.getElementById('editor').textContent==='',
                        events:window.events.length,focusEvents:window.focusTrace.length,
                        submits:window.submitCount,buttons:window.buttonCount});})()""".trimIndent()) {
                        if (accepting.compareAndSet(true, false)) { domResult.set(it); done.countDown() }
                    }
                }
                check(done.await(3, TimeUnit.SECONDS)) { "Idle DOM observation timed out" }
                result.put("dom", JSONObject(JSONTokener(checkNotNull(domResult.get())).nextValue() as String))
            } finally { accepting.set(false) }
            return appendWindowEnvironment(result)
        }

        private fun appendWindowEnvironment(result: JSONObject): JSONObject {
            val windows = inst.getUiAutomation(ReaderLikeServiceFixture.AUTOMATION_FLAGS).windows
            try {
                check(windows.size <= 32) { "Window metadata observation truncated" }
                result.put("imeWindows", windows.count { it.type == AccessibilityWindowInfo.TYPE_INPUT_METHOD })
                    .put("windowCount", windows.size)
            } finally { windows.forEach { it.recycle() } }
            result.put("endElapsedRealtimeMs", SystemClock.elapsedRealtime())
                .put("selectedImeMatchesStock", Settings.Secure.getString(inst.targetContext.contentResolver,
                    Settings.Secure.DEFAULT_INPUT_METHOD) == "com.android.inputmethod.latin/.LatinIME")
            check(result.getBoolean("selectedImeMatchesStock"))
            return result
        }

        fun requireClosed() {
            if (created > 0) check(closed.await(3, TimeUnit.SECONDS)) { "Host destruction/detach not observed" }
            check(created == 1 && destroyed == 1 && detached == 1 && reattached == 0 &&
                unexpectedActivities == 0 && attachedAtCapture && savedInstanceStateNull) { "Incomplete host lifecycle" }
            if (nativeOnly) main {
                val decor = checkNotNull(observedView)
                nativeAfterCloseWebViews = nativeTree(decor).getInt("webViewCount")
                nativeDetachedVerified = !decor.isAttachedToWindow
                check(nativeAfterCloseWebViews == 0 && nativeDetachedVerified)
            }
        }

        fun close() {
            observing.set(false)
            main(cleanup = true) {
                var failure: Throwable? = null
                try { observedView?.removeOnAttachStateChangeListener(this) }
                catch (error: Throwable) { failure = error }
                try {
                    if (registered) {
                        app.unregisterActivityLifecycleCallbacks(this)
                        registered = false
                    }
                } catch (error: Throwable) {
                    if (failure == null) failure = error else if (failure !== error) failure!!.addSuppressed(error)
                } finally {
                    web = null
                    observedView = null
                    activity = null
                }
                failure?.let { throw it }
            }
        }

        fun snapshot() = JSONObject().put("created", created).put("destroyed", destroyed)
            .put("detached", detached).put("reattached", reattached).put("attachedAtCapture", attachedAtCapture)
            .put("unexpectedActivities", unexpectedActivities).put("savedInstanceStateNull", savedInstanceStateNull)
            .apply { if (nativeOnly) put("observedViewKind", "decor")
                .put("nativeAfterCloseWebViews", nativeAfterCloseWebViews).put("nativeDetachedVerified", nativeDetachedVerified) }

        private fun maybeClosed() { if (destroyed == 1 && detached == 1) closed.countDown() }
        override fun onActivityCreated(value: Activity, state: Bundle?) {
            if (!observing.get()) return
            if (value.javaClass == BotServiceActivity::class.java && activity == null) {
                activity = value
                savedInstanceStateNull = state == null
                created++
            }
            else unexpectedActivities++
        }
        override fun onActivityDestroyed(value: Activity) {
            if (observing.get() && value === activity) { destroyed++; maybeClosed() }
        }
        override fun onViewDetachedFromWindow(value: View) {
            if (observing.get() && value === observedView) { detached++; maybeClosed() }
        }
        override fun onViewAttachedToWindow(value: View) { if (observing.get() && value === observedView) reattached++ }
        override fun onActivityStarted(value: Activity) {}
        override fun onActivityResumed(value: Activity) {}
        override fun onActivityPaused(value: Activity) {}
        override fun onActivityStopped(value: Activity) {}
        override fun onActivitySaveInstanceState(value: Activity, state: Bundle) {}
    }

    companion object {
        private val binding = ReaderLikeClassBinding("host-lifecycle")
        private fun emit(key: String, value: JSONObject) {
            val text = value.toString()
            check(text.toByteArray(Charsets.UTF_8).size <= 32 * 1024)
            InstrumentationRegistry.getInstrumentation().sendStatus(2, Bundle().apply { putString(key, text) })
        }
        @BeforeClass @JvmStatic fun bind() {
            val inst = InstrumentationRegistry.getInstrumentation()
            val args = InstrumentationRegistry.getArguments()
            check(BuildConfig.DEBUG && Build.VERSION.SDK_INT == 35 && Build.HARDWARE in setOf("ranchu", "goldfish"))
            check(inst.targetContext.packageName == "io.woowtech.agent.pocomediaqa")
            check(args.getString("enableHostLifecycleDiagnostic") == "true" &&
                args.getString("enableReaderLikeService") == "true" && args.getString("expectedProductWebView") == "preserving")
            check(args.getString("enableFailedEditableDomChildProbe") != "true")
            val titleSelector = args.getString("class") in setOf(
                BotWebHostLifecycleDeviceTest::class.java.name + "#textareaAfterTwelveHostsWithTitleSham",
                BotWebHostLifecycleDeviceTest::class.java.name + "#textareaAfterTwelveHostsWithTitleUpdate")
            check((args.getString("enableFailedEditableTitleProbe") == "true") == titleSelector)
            if (titleSelector) check(args.getString("enableFailedEditableNativeFocusProbe") != "true")
            binding.setUp()
        }
        @AfterClass @JvmStatic fun restore() {
            var primary: Throwable? = null
            try { binding.tearDown() } catch (failure: Throwable) { primary = failure }
            try { emit("host_lifecycle_class_cleanup", JSONObject().put("schema", 1).put("passed", primary == null)) }
            catch (failure: Throwable) {
                if (primary == null) primary = failure else if (primary !== failure) primary!!.addSuppressed(failure)
            }
            primary?.let { throw it }
        }
    }
}
