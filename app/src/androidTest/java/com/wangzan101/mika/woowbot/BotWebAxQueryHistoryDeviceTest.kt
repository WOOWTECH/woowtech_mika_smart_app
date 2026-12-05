package com.wangzan101.mika.woowbot

import android.app.BroadcastOptions
import android.content.ComponentName
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Process
import android.os.ResultReceiver
import android.os.SystemClock
import android.provider.Settings
import android.view.accessibility.AccessibilityNodeInfo
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import org.json.JSONArray
import org.json.JSONObject
import org.junit.AfterClass
import org.junit.BeforeClass
import org.junit.Test
import org.junit.runner.RunWith
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

/** Warm-process traversal-history control; not a cache-hit trace or product workaround.
 * Side-channel native/DOM admission is identical. Three predecessor slots at 0/3/6s,
 * close after 9s; only the traverse arm walks AX. System-initiated AX is not disabled.
 * Public AX IPC is not a hard time bound: slot overruns make the comparison ineligible.
 */
@RunWith(AndroidJUnit4::class)
class BotWebAxQueryHistoryDeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val context = inst.targetContext
    private val automation get() = binding.service.automation
    private val replies = mutableListOf<Reply>()
    private val watches = mutableListOf<ProcessWatch>()
    private val instances = mutableSetOf<String>()
    private var readerBefore: JSONObject? = null
    private var readerAfter: JSONObject? = null
    private var readerStable = true
    private var settingsStable = true
    private var settingsBaseline: String? = null
    private var fixtureHash: String? = null
    private var actionAttempts = 0
    private var actionAccepted: Boolean? = null
    private var phase = "admission"
    private var measurementValid = true
    private var predecessorTraversals = 0
    private var targetTraversals = 0

    companion object {
        private const val SELECTOR = "com.wangzan101.mika.woowbot.BotWebAxQueryHistoryDeviceTest#textareaActionClickAfterElevenHosts"
        private val binding = ReaderLikeClassBinding("ax-query-history")
        @BeforeClass @JvmStatic fun bindReader() {
            val inst = InstrumentationRegistry.getInstrumentation()
            val args = InstrumentationRegistry.getArguments()
            check(BuildConfig.DEBUG && BuildConfig.WOOWTECHBOT_ENABLED)
            check(Build.VERSION.SDK_INT == 35 && Build.HARDWARE in setOf("ranchu", "goldfish"))
            check(inst.targetContext.packageName == "io.woowtech.agent.pocomediaqa")
            check(inst.context.packageName == inst.targetContext.packageName + ".test")
            check(args.getString("class") == SELECTOR)
            check(args.getString("enableWebViewAxQueryHistory") == "true")
            check(args.getString("axQueryHistoryArm") in setOf("traverse", "no_query"))
            binding.setUp()
        }
        @AfterClass @JvmStatic fun restoreReader() = binding.tearDown()
    }

    /** Every caller waits off main; late callbacks never mutate a delivered receipt. */
    private class Reply : ResultReceiver(Handler(Looper.getMainLooper())) {
        val active = AtomicBoolean(true)
        val count = AtomicInteger()
        val data = AtomicReference<Bundle?>()
        private val done = CountDownLatch(1)
        override fun onReceiveResult(code: Int, resultData: Bundle?) {
            if (!active.get()) return
            count.incrementAndGet()
            data.compareAndSet(null, Bundle(resultData ?: Bundle()).apply { putInt("resultCode", code) })
            done.countDown()
        }
        fun await(ms: Long): Bundle {
            check(Looper.myLooper() != Looper.getMainLooper())
            if (!done.await(ms, TimeUnit.MILLISECONDS)) {
                active.set(false)
                throw AssertionError("Fixture reply timeout")
            }
            check(count.get() == 1) { "Duplicate fixture reply" }
            return checkNotNull(data.get())
        }
    }

    private fun reply() = Reply().also { check(replies.size < 4096); replies += it }
    private fun broadcast(intent: Intent) = context.sendBroadcast(intent.setPackage(inst.context.packageName), null,
        BroadcastOptions.makeBasic().setShareIdentityEnabled(true).toBundle())

    private fun readerIdentity(): JSONObject = try { readReaderIdentity() } catch (failure: Throwable) {
        readerStable = false
        throw failure
    }

    private fun readReaderIdentity(): JSONObject {
        val nonce = UUID.randomUUID().toString()
        val receiver = reply()
        broadcast(Intent(ReaderLikeAccessibilityService.QUERY).putExtra("operation", "identity")
            .putExtra("syntheticOptIn", true).putExtra("processLifetimeOptIn", true)
            .putExtra("nonce", nonce).putExtra("deadline", SystemClock.elapsedRealtime() + 1_500)
            .putExtra("reply", receiver))
        val b = receiver.await(1_800)
        check(b.getInt("resultCode", -1) == 0 && b.getInt("schema", -1) == 1)
        check(b.getString("nonce") == nonce && b.getString("status") == "identity")
        check(b.getBoolean("connected") && b.getBoolean("readerProcess"))
        check(b.getInt("pid", -1) > 0 && b.getInt("pid") != Process.myPid() && b.getInt("generation", -1) > 0)
        for (key in listOf("processToken", "serviceToken")) check(b.getString(key)?.matches(Regex("[0-9a-f-]{36}")) == true)
        val d = JSONObject().put("pid", b.getInt("pid")).put("processToken", b.getString("processToken"))
            .put("serviceToken", b.getString("serviceToken")).put("generation", b.getInt("generation"))
            .put("connected", true).put("readerProcess", true)
        val before = readerBefore
        if (before == null) readerBefore = d else {
            val same = listOf("pid", "processToken", "serviceToken", "generation").all { before.get(it) == d.get(it) }
            readerStable = readerStable && same
            check(same) { "Reader process or binding lifetime changed" }
        }
        readerAfter = d
        return d
    }

    private fun settingsIdentity(): String = try { readSettingsIdentity() } catch (failure: Throwable) {
        settingsStable = false
        throw failure
    }

    private fun readSettingsIdentity(): String {
        val resolver = context.contentResolver
        val values = listOf("enabled_accessibility_services", "accessibility_enabled", "touch_exploration_enabled",
            "default_input_method", "show_ime_with_hard_keyboard").map { Settings.Secure.getString(resolver, it) ?: "<null>" } +
            listOf("window_animation_scale", "transition_animation_scale", "animator_duration_scale")
                .map { Settings.Global.getString(resolver, it) ?: "<null>" } +
            listOf(context.resources.configuration.fontScale.toString(), context.resources.configuration.densityDpi.toString(),
                context.resources.configuration.orientation.toString(), automation.serviceInfo.flags.toString())
        val hash = MessageDigest.getInstance("SHA-256").digest(values.joinToString("\u0000").toByteArray())
            .joinToString("") { "%02x".format(it) }
        if (settingsBaseline == null) settingsBaseline = hash else {
            settingsStable = settingsStable && hash == settingsBaseline
            check(settingsStable) { "Observed UI settings changed" }
        }
        return hash
    }

    private class ProcessWatch(val pid: Int, val token: String, val binder: IBinder) {
        val active = AtomicBoolean(true)
        val deaths = AtomicInteger()
        val deathAt = AtomicLong(-1)
        private val recipient = IBinder.DeathRecipient {
            if (active.get()) { deaths.incrementAndGet(); deathAt.compareAndSet(-1, SystemClock.elapsedRealtime()) }
        }
        init { check(binder.isBinderAlive); binder.linkToDeath(recipient, 0) }
        fun close() {
            active.set(false)
            if (binder.isBinderAlive) check(binder.unlinkToDeath(recipient, 0))
            else try { binder.unlinkToDeath(recipient, 0) } catch (_: NoSuchElementException) {
                check(deaths.get() == 1) { "Death-recipient removal is uncertain" }
            }
        }
        fun json() = JSONObject().put("pid", pid).put("processToken", token)
            .put("binderAlive", binder.isBinderAlive).put("deathCount", deaths.get()).put("deathAtElapsedRealtimeMs", deathAt.get())
    }

    private inner class Host(val index: Int, val row: JSONObject) {
        val nonce = UUID.randomUUID().toString()
        val created = reply()
        val closed = reply()
        val request = UUID.randomUUID().toString()
        var identity: Bundle? = null
        var closeSent = false
        var snapshotRequest = 0
        var lastSampleNumber = 0
        lateinit var watch: ProcessWatch
        fun launch() {
            val reader = checkNotNull(readerBefore)
            inst.context.startActivity(Intent().setClassName(inst.context.packageName, ReaderLikeWebViewControlActivity::class.java.name)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
                .putExtra("nonce", nonce).putExtra("createdReply", created).putExtra("closedReply", closed)
                .putExtra("processLifetimeOptIn", true).putExtra("exitAfterClose", false)
                .putExtra("axQueryHistoryOptIn", true)
                .putExtra("instrumentationPid", Process.myPid()).putExtra("readerPid", reader.getInt("pid")))
            val b = created.await(10_000)
            identity = b
            check(b.getInt("resultCode", -1) == 0 && b.getInt("schema", -1) == 1 && b.getString("nonce") == nonce)
            check(b.getBoolean("savedStateNull") && !b.getBoolean("exitAfterClose"))
            val instance = checkNotNull(b.getString("instance"))
            check(instance.matches(Regex("[0-9a-f-]{36}")) && instances.add(instance))
            val pid = b.getInt("pid", -1)
            val token = checkNotNull(b.getString("processToken"))
            check(pid > 0 && pid != Process.myPid() && pid != reader.getInt("pid"))
            check(token.matches(Regex("[0-9a-f-]{36}")))
            val binder = checkNotNull(b.getBinder("processBinder"))
            watch = watches.find { it.pid == pid && it.token == token } ?: ProcessWatch(pid, token, binder).also { watches += it }
            check(watch.binder == binder && watch.binder.isBinderAlive && watch.deaths.get() == 0)
            row.put("identity", JSONObject().put("pid", pid).put("processToken", token).put("instance", instance)
                .put("savedStateNull", true).put("exitAfterClose", false).put("distinctFromInstrumentationAndReader", true))
        }
        fun close() {
            check(!closeSent) { "Do not resend close" }
            closeSent = true
            val b = checkNotNull(identity) { "Cannot authorize close without creation identity" }
            broadcast(Intent(ReaderLikeWebViewControlActivity.COMMAND).putExtra("operation", "close")
                .putExtra("nonce", nonce).putExtra("instance", b.getString("instance")).putExtra("closeRequestId", request))
            val ack = closed.await(15_000)
            val out = JSONObject().put("status", "failed")
            row.put("cleanup", out)
            check(ack.getInt("resultCode", -1) == 0 && ack.getInt("schema", -1) == 1)
            check(ack.getString("nonce") == nonce && ack.getString("instance") == b.getString("instance") && ack.getString("closeRequestId") == request)
            check(ack.getInt("pid", -1) == b.getInt("pid") && ack.getString("processToken") == b.getString("processToken"))
            for (key in listOf("callbacksRemoved", "receiverRemoved", "viewDetached", "webDestroyed", "superDestroyed")) {
                out.put(key, ack.getBoolean(key)); check(ack.getBoolean(key)) { "Host cleanup incomplete" }
            }
            check(created.count.get() == 1 && closed.count.get() == 1)
            out.put("status", "passed").put("ackCount", closed.count.get()).put("identityMatched", true)
        }
    }

    private data class Sample(val summary: JSONObject, val raw: JSONObject?, val target: AccessibilityNodeInfo?) : AutoCloseable {
        override fun close() { target?.recycle() }
    }

    /** A nonce/instance/request-bound copy of the existing periodic observation, not a new JS read. */
    private fun snapshot(host: Host): Pair<JSONObject, JSONObject?> {
        val started = SystemClock.elapsedRealtime()
        val requestId = UUID.randomUUID().toString()
        val receiver = reply()
        val number = ++host.snapshotRequest
        broadcast(Intent(ReaderLikeWebViewControlActivity.COMMAND).putExtra("operation", "snapshot")
            .putExtra("nonce", host.nonce).putExtra("instance", checkNotNull(host.identity).getString("instance"))
            .putExtra("requestId", requestId).putExtra("requestNumber", number)
            .putExtra("deadline", started + 1_000).putExtra("reply", receiver))
        val b = receiver.await(1_200)
        val received = SystemClock.elapsedRealtime()
        check(b.getInt("resultCode", -1) == 0 && b.getInt("schema", -1) == 1)
        check(b.getString("nonce") == host.nonce && b.getString("instance") == host.identity?.getString("instance"))
        check(b.getString("requestId") == requestId && b.getInt("requestNumber", -1) == number)
        check(b.getInt("pid", -1) == host.watch.pid && b.getString("processToken") == host.watch.token)
        check(b.getBinder("processBinder") == host.watch.binder && b.getBoolean("savedStateNull") && !b.getBoolean("exitAfterClose"))
        val replyAt = b.getLong("replyAtElapsedRealtimeMs", -1)
        check(replyAt in started..(started + 1_000) && received - started <= 1_200)
        val status = b.getString("status")
        check(status in setOf("observed", "loading")) { "Snapshot protocol status rejected" }
        val sampleAt = b.getLong("sampleAtElapsedRealtimeMs", -1)
        val sampleNumber = b.getInt("sampleNumber", -1)
        check(sampleNumber >= host.lastSampleNumber && sampleNumber >= 0)
        host.lastSampleNumber = sampleNumber
        val meta = JSONObject().put("status", status).put("requestNumber", number).put("sampleNumber", sampleNumber)
            .put("requestAtMs", started).put("replyAtMs", replyAt).put("receivedAtMs", received).put("sampleAtMs", sampleAt)
            .put("ageAtReceiveMs", if (sampleAt > 0) received - sampleAt else JSONObject.NULL)
        if (status == "loading") { check(!b.containsKey("snapshot")); return meta to null }
        check(sampleNumber > 0 && sampleAt in 1..replyAt && replyAt - sampleAt <= 500 && received - sampleAt <= 750)
        val encoded = checkNotNull(b.getString("snapshot"))
        check(encoded.toByteArray().size <= 8_192)
        return meta to JSONObject(encoded)
    }

    private fun sample(host: Host, queryAx: Boolean): Sample {
        val (meta, state) = try { snapshot(host) } catch (failure: Throwable) {
            measurementValid = false
            throw failure
        }
        val d = JSONObject().put("snapshot", meta).put("axQueried", queryAx)
        var field: AccessibilityNodeInfo? = null
        try {
            if (state != null) {
                check(state.getString("nonce") == host.nonce && state.getString("instance") == host.identity?.getString("instance"))
                val life = state.getJSONObject("processLifetime")
                check(life.getInt("pid") == host.watch.pid && life.getString("token") == host.watch.token && life.getBoolean("savedStateNull"))
                check(state.getString("webViewClass") == "android.webkit.WebView")
                val hash = state.getString("fixtureSha256")
                check(hash.matches(Regex("[0-9a-f]{64}")))
                if (fixtureHash == null) fixtureHash = hash else check(hash == fixtureHash)
                check(state.getString("webviewPackage") == "com.android.webview" && state.getString("webviewVersion") == "124.0.6367.219")
                d.put("fixtureSha256", hash).put("providerPackage", state.getString("webviewPackage"))
                    .put("providerVersion", state.getString("webviewVersion"))
                d.put("native", JSONObject().put("attached", life.getBoolean("attached")).put("shown", life.getBoolean("shown"))
                    .put("windowFocus", state.getBoolean("windowFocus")).put("viewFocus", state.getBoolean("viewFocus"))
                    .put("width", life.getInt("width")).put("height", life.getInt("height"))
                    .put("windowId", life.getInt("windowId")).put("imeKnown", life.getBoolean("imeKnown"))
                    .put("imeVisible", state.getBoolean("imeVisible")))
                val services = state.getJSONArray("enabledServicesVisibleToApp")
                d.put("readerVisibleToHost", state.getBoolean("managerEnabled") && (0 until services.length()).any {
                    ComponentName.unflattenFromString(services.getJSONObject(it).getString("id")) == binding.service.component
                })
                check(state.getInt("sequence") == 0 && !state.getBoolean("accepted") && state.getString("error").isEmpty())
                val dom = state.getJSONObject("dom")
                val domPhase = processLifetimeDomPhase(dom.opt("ready"), dom.opt("documentReadyState"), dom.opt("fixtureInitialized"), dom.opt("active"))
                if (domPhase == "loading") d.put("dom", JSONObject().put("ready", false))
                else {
                    check(dom.get("hasFocus") is Boolean && dom.get("composer") is String && dom.get("editor") is String)
                    for (key in listOf("submitCount", "buttonCount")) check(dom.get(key) is Int && dom.getInt(key) >= 0)
                    val trace = dom.getJSONArray("trace")
                    fun count(type: String, id: String? = null) = (0 until trace.length()).count {
                        val e = trace.getJSONObject(it); e.getString("type") == type && (id == null || e.getString("id") == id)
                    }
                    d.put("dom", JSONObject().put("ready", true).put("active", dom.getString("active")).put("hasFocus", dom.getBoolean("hasFocus"))
                        .put("composerEmpty", dom.getString("composer").isEmpty()).put("editorEmpty", dom.getString("editor").isEmpty())
                        .put("events", dom.getJSONArray("events").length()).put("trace", trace.length())
                        .put("composerFocusin", count("focusin", "composer")).put("focusout", count("focusout"))
                        .put("submitCount", dom.getInt("submitCount")).put("buttonCount", dom.getInt("buttonCount")))
                }
            }
            if (!queryAx) { d.put("ax", JSONObject.NULL); return Sample(d, state, null) }
            if (host.index < 12) predecessorTraversals++ else targetTraversals++
            val started = SystemClock.elapsedRealtime()
            var visits = 0; var webNodes = 0; var editables = 0; var buttons = 0; var matches = 0
            var complete = true; var truncated = false
            val childCounts = JSONArray()
            val root = automation.rootInActiveWindow
            val window = root?.windowId ?: -1
            val packageMatched = root?.packageName?.toString() == inst.context.packageName
            fun walk(node: AccessibilityNodeInfo, depth: Int, insideWeb: Boolean) {
                if (visits >= 256 || depth > 32 || SystemClock.elapsedRealtime() - started >= 1_000) { truncated = true; return }
                visits++
                if (node.packageName?.toString() != inst.context.packageName || node.windowId != window) { complete = false; return }
                val klass = node.className?.toString()
                val web = insideWeb || klass == "android.webkit.WebView"
                if (klass == "android.webkit.WebView") { webNodes++; childCounts.put(node.childCount) }
                if (web && node.isEditable) {
                    editables++
                    if (WebFocusNodeLabels.matches(node, "訊息輸入") && node.isVisibleToUser && node.isEnabled &&
                        node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_CLICK }) {
                        matches++; if (field == null) field = AccessibilityNodeInfo.obtain(node)
                    }
                }
                if (web && klass == "android.widget.Button") buttons++
                for (i in 0 until node.childCount) {
                    if (visits >= 256 || SystemClock.elapsedRealtime() - started >= 1_000) { truncated = true; break }
                    val child = node.getChild(i)
                    if (child == null) { complete = false; continue }
                    try { walk(child, depth + 1, web) } finally { child.recycle() }
                }
            }
            try { if (root != null && packageMatched && window >= 0) walk(root, 0, false) else complete = false }
            finally { root?.recycle() }
            val elapsed = SystemClock.elapsedRealtime() - started
            if (elapsed >= 1_000) truncated = true
            d.put("ax", JSONObject().put("startMs", started).put("durationMs", elapsed).put("windowId", window)
                .put("rootPackageMatched", packageMatched).put("nativeWindowMatched", window >= 0 && d.optJSONObject("native")?.optInt("windowId", -1) == window)
                .put("nodes", visits).put("webNodes", webNodes).put("webChildren", childCounts).put("editableNodes", editables)
                .put("buttonNodes", buttons).put("textareaMatches", matches).put("complete", complete && !truncated).put("truncated", truncated))
            return Sample(d, state, field)
        } catch (failure: Throwable) { measurementValid = false; field?.recycle(); throw failure }
    }

    private fun nativeReady(s: JSONObject): Boolean {
        val n = s.optJSONObject("native") ?: return false
        return s.getJSONObject("snapshot").optString("status") == "observed" && s.optBoolean("readerVisibleToHost") &&
            n.getInt("windowId") >= 0 &&
            n.getBoolean("attached") && n.getBoolean("shown") && n.getBoolean("windowFocus") &&
            n.getInt("width") > 0 && n.getInt("height") > 0 && n.getBoolean("imeKnown") &&
            s.optJSONObject("dom")?.optBoolean("ready") == true
    }
    private fun idle(s: JSONObject) {
        val d = s.getJSONObject("dom")
        check(d.getString("active") == "BODY" && d.getBoolean("composerEmpty") && d.getBoolean("editorEmpty"))
        check(d.getInt("events") == 0 && d.getInt("trace") == 0 && d.getInt("submitCount") == 0 && d.getInt("buttonCount") == 0)
        check(!s.getJSONObject("native").getBoolean("imeVisible"))
    }
    private fun awaitSample(host: Host, key: String, timeout: Long, queryAx: Boolean, condition: (Sample) -> Boolean): Sample {
        val deadline = SystemClock.elapsedRealtime() + timeout
        do {
            val current = sample(host, queryAx)
            host.row.put(key, current.summary)
            try {
                if (SystemClock.elapsedRealtime() < deadline && condition(current)) return current
            } catch (failure: Throwable) { current.close(); throw failure }
            current.close()
            if (SystemClock.elapsedRealtime() < deadline) SystemClock.sleep(200)
        } while (SystemClock.elapsedRealtime() < deadline)
        throw AssertionError("Query-history $key deadline; original readiness/action failure retained")
    }

    private fun axReady(s: JSONObject): Boolean = s.optJSONObject("ax")?.let {
        it.optBoolean("complete") && !it.optBoolean("truncated", true) && it.optBoolean("nativeWindowMatched")
    } == true

    private fun fixedPredecessorSamples(host: Host, traverse: Boolean) {
        val start = SystemClock.elapsedRealtime()
        val slots = JSONArray()
        val schedule = JSONObject().put("startMs", start).put("slots", slots).put("verified", false)
        host.row.put("sampling", schedule)
        for ((index, offset) in listOf(0L, 3_000L, 6_000L).withIndex()) {
            val remaining = start + offset - SystemClock.elapsedRealtime()
            if (remaining > 0) SystemClock.sleep(remaining)
            val actual = SystemClock.elapsedRealtime() - start
            val slot = JSONObject().put("index", index).put("offsetMs", offset).put("actualStartMs", actual)
            slots.put(slot)
            check(actual in offset..(offset + 500)) { "Sampling slot missed; no catch-up query" }
            sample(host, traverse).use { current ->
                slot.put("sample", current.summary)
                check(nativeReady(current.summary)); idle(current.summary)
                if (traverse) check(axReady(current.summary)) { "Incomplete predecessor traversal" }
            }
            val finished = SystemClock.elapsedRealtime() - start
            slot.put("actualEndMs", finished)
            check(finished - actual <= 2_500 && finished <= offset + 3_000) { "Sampling slot overrun" }
        }
        val remaining = start + 9_000 - SystemClock.elapsedRealtime()
        if (remaining > 0) SystemClock.sleep(remaining)
        val elapsed = SystemClock.elapsedRealtime() - start
        schedule.put("elapsedMs", elapsed)
        check(elapsed in 9_000..9_500)
        schedule.put("verified", true)
    }

    @Test fun textareaActionClickAfterElevenHosts() {
        check(Looper.myLooper() != Looper.getMainLooper())
        val arm = InstrumentationRegistry.getArguments().getString("axQueryHistoryArm")!!
        val cycles = JSONArray()
        val boundary = JSONObject()
        var primary: Throwable? = null
        var current: Host? = null
        var boundaryVerified = false
        var targetProcessVerified = false
        var targetAdmitted = false
        var targetStatus = "not_run"
        val errors = JSONArray()
        fun retain(failure: Throwable) {
            if (primary == null) primary = failure else if (primary !== failure) primary!!.addSuppressed(failure)
            if (errors.length() < 16) errors.put(failure.javaClass.simpleName.take(96))
        }
        try {
            binding.beforeMethod()
            readerIdentity(); settingsIdentity()
            for (index in 1..12) {
                phase = "cycle_${index}_create"
                readerIdentity(); settingsIdentity()
                val row = JSONObject().put("index", index).put("role", if (index == 12) "target" else "predecessor")
                    .put("status", "not_run").put("actionAttempts", 0).put("manualConnections", 0)
                cycles.put(row)
                val host = Host(index, row)
                current = host
                try {
                    host.launch()
                    val first = watches.first()
                    check(host.watch === first && first.binder.isBinderAlive && first.deaths.get() == 0) { "Unexpected host process replacement" }
                    if (index == 12) targetProcessVerified = true
                    phase = "cycle_${index}_host_ready"
                    awaitSample(host, "ready", 35_000, false) { nativeReady(it.summary) }.use { idle(it.summary) }
                    if (index < 12) {
                        phase = "cycle_${index}_fixed_sampling"
                        fixedPredecessorSamples(host, arm == "traverse")
                    }
                    if (index == 12) {
                        targetAdmitted = true
                        phase = "target_readiness"
                        awaitSample(host, "beforeAction", 35_000, true) { nativeReady(it.summary) && axReady(it.summary) && it.summary.getJSONObject("ax").getInt("textareaMatches") == 1 }.use { ready ->
                            idle(ready.summary)
                            phase = "target_action_click"
                            actionAttempts++
                            row.put("actionAttempts", actionAttempts)
                            actionAccepted = checkNotNull(ready.target).performAction(AccessibilityNodeInfo.ACTION_CLICK)
                            row.put("actionAccepted", actionAccepted)
                            check(actionAccepted == true) { "Original ACTION_CLICK rejected" }
                        }
                        phase = "target_dom_focus"
                        awaitSample(host, "afterAction", 8_000, true) {
                            nativeReady(it.summary) && axReady(it.summary) && it.summary.getJSONObject("dom").let { d ->
                                d.getString("active") == "composer" && d.getBoolean("hasFocus") && d.getInt("composerFocusin") == 1
                            }
                        }.use {
                            val d = it.summary.getJSONObject("dom")
                            check(d.getBoolean("composerEmpty") && d.getBoolean("editorEmpty") && d.getInt("events") == 0 &&
                                d.getInt("focusout") == 0 && d.getInt("submitCount") == 0 && d.getInt("buttonCount") == 0)
                        }
                        targetStatus = "passed"
                    }
                    row.put("status", "passed")
                } catch (failure: Throwable) {
                    row.put("status", "failed").put("failurePhase", phase).put("errorType", failure.javaClass.simpleName.take(96))
                    if (index == 12) targetStatus = "failed"
                    throw failure
                } finally {
                    // Every step is attempted; a cleanup error cannot replace the original target error.
                    try { host.close() } catch (failure: Throwable) {
                        row.put("cleanup", JSONObject().put("status", "failed").put("errorType", failure.javaClass.simpleName.take(96)))
                        retain(failure)
                    }
                    current = null
                }
                if (row.getJSONObject("cleanup").getString("status") != "passed") throw checkNotNull(primary)
                readerIdentity(); settingsIdentity()
                if (index == 11) {
                    phase = "process_boundary"
                    val first = watches.first()
                    val start = SystemClock.elapsedRealtime()
                    boundary.put("before", first.json()).put("startElapsedRealtimeMs", start).put("quietDelayMs", 2_000)
                    var polls = 0
                    repeat(20) { tick ->
                        // Identical finite schedule; neither branch exits early when death arrives.
                        first.binder.isBinderAlive; polls++
                        val remaining = start + (tick + 1) * 100 - SystemClock.elapsedRealtime()
                        if (remaining > 0) SystemClock.sleep(remaining)
                    }
                    boundary.put("polls", polls).put("actualDelayMs", SystemClock.elapsedRealtime() - start).put("after", first.json())
                    readerIdentity(); settingsIdentity()
                    boundaryVerified = first.deaths.get() == 0 && first.binder.isBinderAlive &&
                        boundary.getLong("actualDelayMs") in 2_000..2_500
                    boundary.put("verified", boundaryVerified)
                    check(boundaryVerified) { "Host process lifetime boundary not proven" }
                }
            }
        } catch (failure: Throwable) {
            // Preserve a target exception as primary even when its finally already recorded cleanup errors.
            val cleanup = primary
            primary = failure
            if (cleanup != null && cleanup !== failure) failure.addSuppressed(cleanup)
            if (errors.length() < 16) errors.put(failure.javaClass.simpleName.take(96))
        } finally {
            var methodCleanup = true
            try {
                binding.afterMethod("remaining host" to { current?.let { if (!it.closeSent) it.close() } },
                    "reader identity" to { readerIdentity() }, "settings identity" to { settingsIdentity() })
            } catch (failure: Throwable) { methodCleanup = false; retain(failure) }
            replies.forEach { it.active.set(false) }
            var repliesValid = true
            replies.forEach { if (it.count.get() != 1) repliesValid = false }
            if (!repliesValid) retain(AssertionError("Missing or duplicate fixture replies"))
            var watcherCleanup = true
            val targetAlive = targetProcessVerified && watches.lastOrNull()?.let { it.binder.isBinderAlive && it.deaths.get() == 0 } == true
            if (targetProcessVerified && !targetAlive) retain(AssertionError("Target host process unexpectedly died"))
            watches.forEach { try { it.close() } catch (failure: Throwable) { watcherCleanup = false; retain(failure) } }
            val predecessors = cycles.length() >= 11 && (0 until 11).all { cycles.getJSONObject(it).getString("status") == "passed" }
            val cleanup = cycles.length() == 12 && (0 until 12).all {
                cycles.getJSONObject(it).optJSONObject("cleanup")?.optString("status") == "passed"
            } && repliesValid && watcherCleanup && methodCleanup
            val processProven = boundaryVerified && watches.size == 1 &&
                cycles.length() == 12 && targetProcessVerified && targetAlive
            val targetRow = cycles.optJSONObject(11)
            val lastTarget = targetRow?.optJSONObject(if (phase == "target_dom_focus") "afterAction" else "beforeAction")
            val targetObservationValid = targetAdmitted && lastTarget != null && nativeReady(lastTarget) && axReady(lastTarget)
            val expectedTraversals = if (arm == "traverse") 33 else 0
            val eligible = predecessors && cleanup && readerStable && readerBefore != null && readerAfter != null &&
                settingsStable && settingsBaseline != null && processProven && targetObservationValid && measurementValid &&
                predecessorTraversals == expectedTraversals
            val result = JSONObject().put("schema", 1).put("arm", arm).put("status", if (primary == null) "passed" else "failed")
                .put("targetStatus", targetStatus).put("contrastEligible", eligible).put("predecessorsAllPassed", predecessors)
                .put("allCycleCleanupPassed", cleanup).put("sameReaderLifetime", readerStable && readerBefore != null && readerAfter != null)
                .put("processBoundaryVerified", processProven).put("settingsUnchanged", settingsStable && settingsBaseline != null)
                .put("settingsSha256", settingsBaseline ?: JSONObject.NULL).put("fixtureSha256", fixtureHash ?: JSONObject.NULL)
                .put("instrumentationPid", Process.myPid()).put("actionAttempts", actionAttempts)
                .put("actionAccepted", actionAccepted ?: JSONObject.NULL).put("originalFailureRetained", targetStatus == "failed")
                .put("manualConnections", 0).put("cycles", cycles).put("boundary", boundary)
                .put("measurementValid", measurementValid).put("targetObservationValid", targetObservationValid)
                .put("explicitPredecessorTraversals", predecessorTraversals).put("targetTraversals", targetTraversals)
                .put("readerBefore", readerBefore ?: JSONObject.NULL).put("readerAfter", readerAfter ?: JSONObject.NULL)
                .put("replyCountsVerified", repliesValid).put("watcherCleanup", watcherCleanup).put("methodCleanup", methodCleanup)
                .put("targetProcessAliveAfterCleanup", targetAlive).put("errorTypes", errors)
                .put("scope", "explicit_predecessor_ax_traversal_not_all_system_queries")
                .put("schedule", JSONObject().put("offsetsMs", JSONArray(listOf(0, 3000, 6000))).put("durationMs", 9000)
                    .put("startToleranceMs", 500).put("slotBudgetMs", 2500))
            try {
                val encoded = result.toString()
                check(encoded.toByteArray().size <= 128 * 1024) { "Query history receipt cap" }
                inst.sendStatus(2, Bundle().apply { putString("webview_ax_query_history", encoded) })
            } catch (failure: Throwable) { retain(failure) }
        }
        primary?.let { throw it }
    }
}
