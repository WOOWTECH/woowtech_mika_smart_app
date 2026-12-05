#!/usr/bin/env python3
"""Execute the exact Kotlin continuation/action methods against small JVM fakes.

No Android runtime, Gradle, network or device. Supply an existing Kotlin compiler
lib directory and Java executable. Temporary classes are removed after the run.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
KT = ROOT / 'app/src/androidTest/java/com/wangzan101/mika/woowbot'


def method(source, signature):
    assert source.count(signature) == 1, signature
    start = source.index(signature)
    opening = source.index('{', start)
    depth = 0
    for i in range(opening, len(source)):
        if source[i] == '{':
            depth += 1
        elif source[i] == '}':
            depth -= 1
            if depth == 0:
                return source[start:i + 1]
    raise AssertionError('Unclosed source method')


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('--java', type=Path, required=True)
    cli.add_argument('--compiler-lib', type=Path, required=True)
    args = cli.parse_args()
    observation = (KT / 'GboardEnableObservation.kt').read_text()
    controls = (KT / 'GboardPanelControls.kt').read_text()
    gate = method(observation, 'fun requireCompleteBeforeNextStage()')
    omission = method(observation, 'internal fun recordOmissionIfSelected(')
    observation_policy = method(observation, 'internal enum class Policy(')
    quiescent = method(observation, 'fun assertQuiescent()')
    perform = method(controls, 'private fun performRecordedAction(')
    refresh_enum = method(controls, 'internal enum class EnableRefreshArm(')
    refresh_policy = method(controls, 'private fun skipEnableRefresh(')
    identity_class = method(controls, 'internal class FocusTargetIdentity<')
    identity_scope = method(controls, 'private fun withFocusIdentity(')
    focused_flow = method(controls, 'fun focusedPaste(')
    focused_guard = method(controls, 'internal fun requireFocusedPasteTarget(')
    progress = method(observation, 'internal class PanelProgress(')
    traversal = method(controls, 'private fun rejectedActionSnapshot(')
    fixture = (KT / 'BotWebImeAccessibilityDeviceTest.kt').read_text()
    setup = method(fixture, 'internal class SetupReadiness {')
    reveal = method(fixture, 'private fun waitForHostReveal(')
    native_ready = method(fixture, 'private fun webReady(')
    wait = method(fixture, 'private fun waitFor(')
    host = (KT / 'GboardClipboardHostComparisonDeviceTest.kt').read_text()
    witness = method(host, 'internal class WitnessState(')
    preserve = method(host, 'internal fun rethrow(')
    complete_tree = method(host, 'internal fun treeComplete(')
    system_package = method(host, 'internal fun systemPackage(')
    resource_classification = method(host, 'internal fun resourceClassification(')
    late_state = method(controls, 'internal class LateDeliveryState(')
    late_receive = method(controls, 'fun receive(raw: String?, error: String? = null)')
    harness = r'''
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class JSONObject() {
    constructor(raw: String): this() { check(raw != "bad") }
    companion object { val NULL = Any(); var failSerialization = false }
    private val fields = linkedMapOf<String, Any?>()
    fun put(key: String, value: Any?): JSONObject { fields[key] = value; return this }
    fun opt(key: String): Any? = fields[key]
    fun optJSONObject(key: String): JSONObject? = fields[key] as? JSONObject
    fun has(key: String): Boolean = fields.containsKey(key)
    fun remove(key: String) { fields.remove(key) }
    fun getBoolean(key: String) = fields[key] as Boolean
    fun getInt(key: String) = fields[key] as Int
    fun optInt(key: String) = fields[key] as? Int ?: 0
    override fun toString(): String { check(!failSerialization); return fields.toString() }
}
class JSONArray(val values: MutableList<Any?> = mutableListOf()) {
    constructor(items: Collection<*>) : this(items.toMutableList())
    fun put(value: Any?): JSONArray { values.add(value); return this }
    fun length() = values.size
    override fun toString() = values.toString()
}
object SystemClock {
    @Volatile var now = 100L
    @Volatile var hook: (() -> Unit)? = null
    fun elapsedRealtime(): Long { hook?.invoke(); return now }
    fun uptimeMillis() = now
    fun sleep(ms: Long) { now += ms }
}
class ReadyNode(val visible: Boolean, val reads: MutableList<String>) {
    val isVisibleToUser get(): Boolean { reads.add("visible"); return visible }
}
class ReadyView(val values: List<Any>, val reads: MutableList<String>) {
    private fun read(index: Int): Any { reads.add(listOf("attached","shown","windowFocus","width","height")[index]); return values[index] }
    val isAttachedToWindow get() = read(0) as Boolean
    val isShown get() = read(1) as Boolean
    fun hasWindowFocus() = read(2) as Boolean
    val width get() = read(3) as Int
    val height get() = read(4) as Int
}
class ReadyWindow(val decorView: ReadyView?)
class ReadyActivity(val window: ReadyWindow)
class ReadyScenario(val view: ReadyView?, val failure: Throwable? = null) {
    var callbacks = 0
    fun onActivity(action: (ReadyActivity) -> Unit) { callbacks++; failure?.let { throw it }; action(ReadyActivity(ReadyWindow(view))) }
}
internal class SetupHarness(var observeClipboardSetupReadiness: Boolean, var scenario: ReadyScenario?,
                            val lookup: () -> ReadyNode?) {
    /* EXACT_SETUP */
    private var setupReadiness: SetupReadiness? = null
    private fun node(label: String): ReadyNode? { check(label == "synthetic-label"); return lookup() }
    private fun findWeb(view: ReadyView?) = view
    /* EXACT_REVEAL */
    /* EXACT_NATIVE_READY */
    /* EXACT_WAIT */
    fun run() = waitForHostReveal("synthetic-label")
    fun summary() = setupReadiness?.summary()
}
internal object FailureWitness {
    /* EXACT_WITNESS */
    /* EXACT_PRESERVE */
    /* EXACT_COMPLETE_TREE */
    /* EXACT_SYSTEM_PACKAGE */
    /* EXACT_RESOURCE_CLASSIFICATION */
}
class GboardEnableObservation { /* EXACT_PROGRESS */ }
class AccessibilityNodeInfo(val trace: MutableList<String>, val kids: List<AccessibilityNodeInfo> = emptyList()) {
    val windowId=7; val packageName="com.google.android.inputmethod.latin"; val actionList=emptyList<Action>()
    val text: CharSequence?=null; val contentDescription: CharSequence?=null; val viewIdResourceName: CharSequence?=null
    val className="synthetic"; val isVisibleToUser=true; val isEnabled=true; val isAccessibilityFocused=false
    val isSelected=false; val isEditable=false; val isScrollable=false; val isChecked=false; val isCheckable=false
    val childCount get()=kids.size
    var childDelay=1L
    fun getChild(index: Int): AccessibilityNodeInfo? { trace.add("child:$index"); SystemClock.now+=childDelay; return kids[index] }
    fun recycle() { trace.add("node-recycle") }
    class Action(val id: Int)
}
class AccessibilityWindowInfo(val node: AccessibilityNodeInfo, val trace: MutableList<String>) {
    companion object { const val TYPE_INPUT_METHOD=2 }
    val id=7; val type=TYPE_INPUT_METHOD
    val root get(): AccessibilityNodeInfo { trace.add("root"); SystemClock.now++; return node }
    fun recycle() { trace.add("window-recycle") }
}
class Automation(val window: AccessibilityWindowInfo, val trace: MutableList<String>) {
    val windows get(): List<AccessibilityWindowInfo> { trace.add("windows"); SystemClock.now++; return listOf(window) }
}
internal class TreeProbe(private val auto: Automation) {
    /* EXACT_TRAVERSAL */
    fun read(active: AtomicBoolean, progress: GboardEnableObservation.PanelProgress?) = rejectedActionSnapshot(7,2100,active,progress)
}
class Node(val accepted: Boolean, val actionFailure: Throwable?, val nodeId: Int = 1, val window: Int = 7) {
    var copies=0; var copyAfterRefresh=-1; var releases=0; var releaseFailure: Throwable?=null
    private var original: Node?=null
    constructor(other: Node) : this(other.accepted, other.actionFailure, other.nodeId, other.window) {
        other.copies++; other.copyAfterRefresh=other.refreshes; original=other
    }
    fun recycle() { original?.let { it.releases++; it.releaseFailure?.let { error -> throw error } } }
    override fun equals(other: Any?) = other is Node && nodeId==other.nodeId && window==other.window
    override fun hashCode() = nodeId*31+window
    var isVisibleToUser = true; var isEnabled = true; var isAccessibilityFocused = true
    val windowId get() = window
    var label: String? = null
    class Action(val id: Int)
    var actionList = listOf(Action(16), Action(64))
    val actionIds = mutableListOf<Int>()
    var actions = 0; var refreshes = 0
    fun refresh(): Boolean { refreshes++; return true }
    fun performAction(action: Int): Boolean {
        check(action == 16 || action == 64); actions++; actionIds.add(action)
        actionFailure?.let { throw it }; return accepted
    }
}
class GboardLanguageInventory {
    class Screen(val nodes: List<Node>, val receipt: JSONObject, val parents: List<Int> = nodes.map { -1 })
}
internal class Observer(var result: JSONObject?, var called: Boolean = true,
               val inFlight: AtomicBoolean = AtomicBoolean(false),
               var emissionFailure: Throwable? = null, val recordFailure: Throwable? = null,
               val policy: Policy = Policy.FULL, val emitFailure: Throwable? = null) {
    /* EXACT_OBSERVATION_POLICY */
    /* EXACT_OMISSION */
    val host="platform"
    var records = 0
    var fullReads = 0
    var emissions = 0
    fun record(window: Int, sequence: Int, action: JSONObject,
               tree: (Int, Long, AtomicBoolean, GboardEnableObservation.PanelProgress) -> JSONObject) {
        check(window == 7 && sequence == 3); records++
        if (recordOmissionIfSelected(action, {
            JSONObject().put("action", action).put("windowId", window).put("sequence", sequence)
        }, { emissions++; emitFailure?.let { throw it } })) return
        fullReads++
        recordFailure?.let { throw it }
    }
    /* EXACT_GATE */
    /* EXACT_QUIESCENT */
}
internal class Controls(private val enableObservation: Observer?, private val enableRefreshArm: EnableRefreshArm? = null) {
    /* EXACT_REFRESH_ENUM */
    /* EXACT_REFRESH_POLICY */
    /* EXACT_IDENTITY_CLASS */
    private var focusIdentity: FocusTargetIdentity<Node>? = null
    /* EXACT_IDENTITY_SCOPE */
    private val pasteObservationWeb: Any? = null
    private val evidence = JSONObject().put("panelStageCount", 4).put("focusedPasteRevision", 1)
    private fun isClipboardPanel() = true
    private fun identity(node: Node): Any = node
    private fun clipboardHeader(node: Node) = node.label == "Clipboard"
    private fun matches(node: Node, labels: Set<String>) = node.label in labels
    private fun clipboardEnabled(nodes: List<Node>) = nodes.any { it.label == "Clipboard" } && nodes.any { it.label == "Turn off clipboard" }
    val screens = mutableListOf<GboardLanguageInventory.Screen>()
    var captures = 0
    private fun observe(name: String, accept: (List<Node>) -> Boolean,
        parentAccept: ((List<Node>, List<Int>) -> Boolean)? = null,
        action: (GboardLanguageInventory.Screen) -> Unit = {}) {
        while (screens.isNotEmpty()) {
            val screen=screens.removeAt(0); captures++
            if (accept(screen.nodes) && (parentAccept?.invoke(screen.nodes,screen.parents) ?: true)) {
                action(screen); return
            }
        }
        error("bounded fake capture timeout")
    }
    /* EXACT_FOCUSED_FLOW */
    /* EXACT_FOCUSED_GUARD */
    fun focusedCopyReleased() = evidence.opt("focusedPasteCopyReleased")
    private fun rejectedActionSnapshot(window: Int, deadline: Long, active: AtomicBoolean, progress: GboardEnableObservation.PanelProgress) = JSONObject()
    private fun recordPasteRefusal(screen: GboardLanguageInventory.Screen, action: JSONObject, original: Throwable) {
        error("Enable failure must never enter paste diagnostics")
    }
    /* EXACT_ACTION */
    fun pair(focus: GboardLanguageInventory.Screen, enable: GboardLanguageInventory.Screen, between: () -> Unit = {}) = withFocusIdentity {
        stage(focus,"clipboard_focus_onboarding",64); between(); stage(enable,"clipboard_enable_onboarding",16)
    }
    fun cleanupObserved() = evidence.opt("focusIdentityCleanup")
    fun run(screen: GboardLanguageInventory.Screen) = performRecordedAction(screen,
        "clipboard_enable_onboarding", setOf("Turn on Clipboard"), listOf(0), 0, 16, true)
    fun stage(screen: GboardLanguageInventory.Screen, name: String, aid: Int) = performRecordedAction(screen,
        name, setOf("Turn on Clipboard"), listOf(0), 0, aid, true)
}
/* EXACT_LATE_STATE */
internal class LateCallback(val state: LateDeliveryState, val slot: Int) {
    val active = AtomicBoolean(true)
    val received = AtomicBoolean(false)
    val done = CountDownLatch(1)
    val request = SystemClock.now
    val requestUptime = request
    init { check(state.begin(slot,request)) }
    fun unknown(error: String) = JSONObject().put("status","unavailable").put("errorType",error)
    /* EXACT_LATE_RECEIVE */
}
fun ready() = JSONObject().put("status", "collected").put("inFlight", false)
    .put("hostState", JSONObject().put("status", "observed"))
    .put("panelState", JSONObject().put("status", "observed")
        .put("snapshot", JSONObject().put("complete", true).put("truncated", false)))
fun main() {
    var cases = 0
    fun runCase(name: String, accepted: Boolean, observer: Observer, pass: Boolean = false,
                actionFailure: Throwable? = null) {
        val node = Node(accepted, actionFailure)
        val screen = GboardLanguageInventory.Screen(listOf(node), JSONObject().put("windowId", 7))
        val beforePoison = observer.inFlight.get()
        val trace = mutableListOf<String>()
        var failure: Throwable? = null
        try {
            Controls(observer).run(screen)
            trace.add("next-query"); trace.add("clipboard-write"); trace.add("paste")
        } catch (caught: Throwable) { failure = caught }
        check(node.actions == 1 && node.refreshes == 1 && observer.records == 1) { "$name action count" }
        check(observer.inFlight.get() == beforePoison) { "$name cleared poison" }
        check((failure == null) == pass) { "$name unexpected outcome: $failure" }
        check(trace == if (pass) listOf("next-query", "clipboard-write", "paste") else emptyList<String>()) { "$name continued" }
        if (actionFailure != null) check(failure === actionFailure) { "$name lost original action exception" }
        else if (!accepted) check(failure is IllegalStateException && failure!!.message == "Panel action refused") { "$name masked false" }
        else if (observer.emissionFailure != null) {
            check(failure !== observer.emissionFailure && failure!!.cause === observer.emissionFailure) { "$name emission identity" }
        }
        val cleanup = mutableListOf<String>()
        fun attempt(label: String, op: () -> Unit) {
            try { op() } catch (secondary: Throwable) {
                if (failure == null) failure = secondary else failure!!.addSuppressed(secondary)
            } finally { cleanup.add(label) }
        }
        attempt("quiescent") { observer.assertQuiescent() }
        attempt("close") { }
        attempt("reader") { }
        attempt("settings") { }
        check(cleanup == listOf("quiescent", "close", "reader", "settings")) { "$name skipped cleanup" }
        cases++
    }
    runCase("complete", true, Observer(ready()), pass = true)
    runCase("explicit not-truncated", true, Observer(ready().put("truncated", false)), pass = true)
    val states: List<Pair<String, () -> Observer>> = listOf(
        "not-invoked" to { Observer(ready(), called = false) },
        "no-result" to { Observer(null) },
        "timeout-poisoned" to { Observer(ready().put("status", "timeout").put("inFlight", true), inFlight = AtomicBoolean(true)) },
        "timeout-late-return" to { Observer(ready().put("status", "timeout")) },
        "currently-in-flight" to { Observer(ready(), inFlight = AtomicBoolean(true)) },
        "recorded-in-flight" to { Observer(ready().put("inFlight", true)) },
        "missing-in-flight" to { Observer(ready().apply { remove("inFlight") }) },
        "wrong-type-in-flight" to { Observer(ready().put("inFlight", 0)) },
        "unavailable" to { Observer(ready().put("status", "unavailable")) },
        "missing-status" to { Observer(ready().apply { remove("status") }) },
        "error" to { Observer(ready().put("errorType", "SyntheticError")) },
        "capped" to { Observer(ready().put("status", "capped").put("truncated", true)) },
        "truncated" to { Observer(ready().put("truncated", true)) },
        "wrong-type-truncated" to { Observer(ready().put("truncated", "false")) },
        "host-missing" to { Observer(ready().apply { remove("hostState") }) },
        "host-unavailable" to { Observer(ready().apply { optJSONObject("hostState")!!.put("status", "unavailable") }) },
        "host-error" to { Observer(ready().apply { optJSONObject("hostState")!!.put("errorType", "SyntheticError") }) },
        "panel-missing" to { Observer(ready().apply { remove("panelState") }) },
        "panel-unavailable" to { Observer(ready().apply { optJSONObject("panelState")!!.put("status", "unavailable") }) },
        "panel-error" to { Observer(ready().apply { optJSONObject("panelState")!!.put("errorType", "SyntheticError") }) },
        "tree-missing" to { Observer(ready().apply { optJSONObject("panelState")!!.remove("snapshot") }) },
        "tree-incomplete" to { Observer(ready().apply { optJSONObject("panelState")!!.optJSONObject("snapshot")!!.put("complete", false) }) },
        "tree-complete-type" to { Observer(ready().apply { optJSONObject("panelState")!!.optJSONObject("snapshot")!!.put("complete", "true") }) },
        "tree-truncated" to { Observer(ready().apply { optJSONObject("panelState")!!.optJSONObject("snapshot")!!.put("truncated", true) }) },
        "tree-truncated-missing" to { Observer(ready().apply { optJSONObject("panelState")!!.optJSONObject("snapshot")!!.remove("truncated") }) },
        "tree-error" to { Observer(ready().apply { optJSONObject("panelState")!!.optJSONObject("snapshot")!!.put("errorType", "SyntheticError") }) },
        "emission-failed" to { Observer(ready(), emissionFailure = IllegalArgumentException("synthetic")) },
        "record-threw" to { Observer(ready(), recordFailure = IllegalArgumentException("synthetic")) }
    )
    for ((name, make) in states) {
        runCase(name, true, make())
        runCase("false-$name", false, make())
        runCase("exception-$name", true, make(), actionFailure = UnsupportedOperationException("synthetic action"))
    }
    runCase("false-complete", false, Observer(ready()))
    println("continuationCases=$cases")

    val originalCases=cases
    fun selected(poison: Boolean=false, emitFailure: Throwable?=null) = Observer(ready(),called=false,
        inFlight=AtomicBoolean(poison),policy=Observer.Policy.OMIT_AFTER_ACCEPTED,emitFailure=emitFailure)
    val omitted=selected()
    runCase("omit-accepted",true,omitted,pass=true)
    check(omitted.fullReads==0 && omitted.emissions==1 && omitted.result?.opt("dataReadAttempted")==false)
    check(omitted.result?.opt("status")=="omitted_by_design")
    val poison=selected(poison=true)
    runCase("omit-poison",true,poison)
    check(poison.fullReads==0 && poison.emissions==1 && poison.inFlight.get())
    val failedEmission=selected(emitFailure=IllegalArgumentException("synthetic emission"))
    runCase("omit-emission",true,failedEmission)
    check(failedEmission.fullReads==0 && failedEmission.emissions==1)
    val refused=selected(); runCase("omit-false-reads-full",false,refused)
    check(refused.fullReads==1 && refused.emissions==0)
    val thrown=selected();val original=UnsupportedOperationException("synthetic action")
    runCase("omit-action-exception-reads-full",true,thrown,actionFailure=original)
    check(thrown.fullReads==1 && thrown.emissions==0)
    val duplicate=selected();duplicate.called=true
    runCase("omit-duplicate",true,duplicate)
    check(duplicate.fullReads==0 && duplicate.emissions==1)
    var omissionCases=cases-originalCases
    // Directly exercise the exact omission route: non-true action/full policy never calls
    // either receipt closure; guards are also replayed with forged receipt mutations.
    for (value in listOf<Any?>(false,null,1,"true")) {
        val o=selected();var touched=false
        check(!o.recordOmissionIfSelected(JSONObject().put("accepted",value),{ touched=true;JSONObject() },{ touched=true }))
        check(!touched && !o.called && !o.inFlight.get());omissionCases++
    }
    val defaultObserver=Observer(null,called=false)
    check(!defaultObserver.recordOmissionIfSelected(JSONObject().put("accepted",true),{ error("default emitted") },{ error("default emitted") }))
    omissionCases++
    val mutations:List<(JSONObject)->Unit> = listOf(
        { it.put("dataReadAttempted",true) },{ it.put("dataReadAttempted",0) },
        { it.put("inFlight",true) },{ it.put("enableObservationPolicy","full") },
        { it.optJSONObject("action")!!.put("accepted",false) },{ it.put("hostState",JSONObject()) },
        { it.put("panelState",JSONObject()) },{ it.put("panelProgress",JSONObject()) },
        { it.put("errorType","Synthetic") },{ it.put("truncated",false) })
    for (mutate in mutations) {
        val o=selected()
        check(o.recordOmissionIfSelected(JSONObject().put("accepted",true),{ JSONObject().put("action",JSONObject().put("accepted",true)) },{}))
        mutate(o.result!!)
        check(runCatching { o.requireCompleteBeforeNextStage() }.isFailure)
        omissionCases++
    }
    val forged=Observer(omitted.result,called=true)
    check(runCatching { forged.requireCompleteBeforeNextStage() }.isFailure);omissionCases++
    println("omissionCases=$omissionCases")

    var progressCases = 0
    fun progressCase(name: String, body: () -> Unit) {
        SystemClock.now=100; SystemClock.hook=null
        try { body() } catch (e: Throwable) { throw AssertionError(name,e) }
        finally { SystemClock.hook=null }
        progressCases++
    }
    val child=GboardEnableObservation.PanelProgress.Phase.CHILD
    for (phase in GboardEnableObservation.PanelProgress.Phase.values().filter { it.wire in listOf("windows","root","child","serialize") }) {
        progressCase("pending-${phase.wire}") {
            val active=AtomicBoolean(true); val p=GboardEnableObservation.PanelProgress(100,2100,active)
            p.started(); SystemClock.now=115; p.enter(phase,if(phase==child) 1 else -1,if(phase==child) 2 else -1)
            SystemClock.now=2101; p.returned(); p.finished()
            val out=p.freeze();check(out.opt("phase")==phase.wire && out.opt("phaseReturnedMs")==-1L)
            check(out.opt("workerReturnedMs")==-1L && active.get())
            check(out.toString().toByteArray().size<2048)
        }
    }
    progressCase("worker-not-scheduled-before-expiry") {
        val p=GboardEnableObservation.PanelProgress(100,2100,AtomicBoolean(true)); SystemClock.now=2100;p.started()
        check(p.freeze().opt("phase")=="not_started")
    }
    progressCase("aggregate-completed-reads") {
        val p=GboardEnableObservation.PanelProgress(100,2100,AtomicBoolean(true));p.started()
        for (n in 1..3) { p.enter(child,0,n-1);SystemClock.now+=n*10;p.returned();p.visited(n) }
        p.enter(GboardEnableObservation.PanelProgress.Phase.SERIALIZE);SystemClock.now+=2;p.returned();p.finished()
        val out=p.freeze()
        check(out.opt("visitedNodes")==3 && out.opt("readsReturned")==3 && out.opt("readsStarted")==3)
        check(out.opt("totalReadMs")==60L && out.opt("maxReadMs")==30L && out.opt("workerReturnedMs")==62L)
    }
    progressCase("failed-read-worker-returned") {
        val p=GboardEnableObservation.PanelProgress(100,2100,AtomicBoolean(true));p.started();p.enter(child,0,0)
        SystemClock.now++;p.finished();val out=p.freeze()
        check(out.opt("phaseReturnedMs")==-1L && out.opt("workerReturnedMs")==1L && out.opt("readsReturned")==0)
    }
    progressCase("frozen-object-cannot-mutate-state") {
        val p=GboardEnableObservation.PanelProgress(100,2100,AtomicBoolean(true));p.started();p.enter(child,0,0)
        val first=p.freeze();val original=first.toString();first.put("phase","tampered")
        p.returned();p.visited(99);p.finished();check(p.freeze().toString()==original)
    }
    progressCase("late-cas-cannot-update-frozen-evidence") {
        val p=GboardEnableObservation.PanelProgress(100,2100,AtomicBoolean(true));p.started();p.enter(child,0,0)
        val entered=CountDownLatch(1);val release=CountDownLatch(1);val threadError=AtomicReference<Throwable?>(null)
        SystemClock.hook={ if(Thread.currentThread().name=="late-test") { entered.countDown();check(release.await(2,TimeUnit.SECONDS)) } }
        val t=Thread({try { p.returned() } catch(e:Throwable){threadError.set(e)}},"late-test");t.start()
        check(entered.await(2,TimeUnit.SECONDS));val frozen=p.freeze().toString();release.countDown();t.join(2000)
        check(!t.isAlive && threadError.get()==null && p.freeze().toString()==frozen)
    }
    progressCase("inactive-before-return") {
        val active=AtomicBoolean(true);val p=GboardEnableObservation.PanelProgress(100,2100,active)
        p.started();p.enter(child,0,0);active.set(false);p.returned();p.visited(1);p.finished()
        val out=p.freeze();check(out.opt("phaseReturnedMs")==-1L && out.opt("visitedNodes")==0)
    }
    progressCase("exact-traversal-query-and-recycle-parity") {
        fun run(withProgress:Boolean):Pair<List<String>,String> {
            SystemClock.now=100;val trace=mutableListOf<String>();val leaf=AccessibilityNodeInfo(trace)
            val root=AccessibilityNodeInfo(trace,listOf(leaf));val active=AtomicBoolean(true)
            val p=if(withProgress) GboardEnableObservation.PanelProgress(100,2100,active) else null
            p?.started();val result=TreeProbe(Automation(AccessibilityWindowInfo(root,trace),trace)).read(active,p)
            p?.finished();if(p!=null) { val o=p.freeze();check(o.opt("visitedNodes")==2 && o.opt("readsReturned")==3) }
            return trace to result.toString()
        }
        val plain=run(false);val instrumented=run(true);check(plain==instrumented)
        check(plain.first.count{it=="windows"}==1 && plain.first.count{it=="root"}==1 && plain.first.count{it=="child:0"}==1)
    }
    progressCase("exact-traversal-late-child-keeps-original-failure") {
        val trace=mutableListOf<String>();val root=AccessibilityNodeInfo(trace,listOf(AccessibilityNodeInfo(trace)));root.childDelay=2001
        val active=AtomicBoolean(true);val p=GboardEnableObservation.PanelProgress(100,2100,active);p.started()
        var failed=false
        try { TreeProbe(Automation(AccessibilityWindowInfo(root,trace),trace)).read(active,p) }
        catch(e:IllegalStateException) { failed=e.message=="Diagnostic expired" }
        p.finished();val out=p.freeze()
        check(failed && out.opt("phase")=="child" && out.opt("phaseReturnedMs")==-1L && out.opt("visitedNodes")==1)
        check(trace.count{it=="child:0"}==1 && trace.count{it=="node-recycle"}==2 && trace.count{it=="window-recycle"}==1)
    }
    println("progressCases=$progressCases")

    var setupCases=0
    fun setupCase(name:String, body:()->Unit) {
        SystemClock.hook=null;SystemClock.now=100
        try { body() } catch(f:Throwable) { throw AssertionError(name,f) }
        setupCases++
    }
    fun failureOf(body:()->Unit):Throwable? { try { body() } catch(f:Throwable){ return f };return null }
    fun last(h:SetupHarness) = checkNotNull(h.summary()?.optJSONObject("last"))
    fun timeout(f:Throwable?) { check(f is AssertionError && f.message=="host did not reveal the website") }
    val good:List<Any> = listOf(true,true,true,320,100)
    setupCase("missing-node-does-not-evaluate-native") {
        var queries=0;val reads=mutableListOf<String>();val s=ReadyScenario(ReadyView(good,reads))
        val h=SetupHarness(true,s){queries++;null};timeout(failureOf{h.run()})
        val o=last(h);check(queries==175 && s.callbacks==0 && reads.isEmpty())
        check(o.opt("labelFound")==false && o.opt("labelVisible")===JSONObject.NULL && o.opt("webReadyEvaluated")==false)
        check(o.opt("nativeViewFound")===JSONObject.NULL && o.opt("webReadyResult")===JSONObject.NULL)
        check(h.summary()!!.opt("elapsedMs")==35000L && h.summary()!!.opt("polls")==175)
    }
    setupCase("hidden-node-does-not-evaluate-native") {
        val reads=mutableListOf<String>();val s=ReadyScenario(ReadyView(good,reads));var queries=0
        val h=SetupHarness(true,s){queries++;ReadyNode(false,reads)};timeout(failureOf{h.run()})
        check(queries==175 && reads==List(175){"visible"} && s.callbacks==0)
        check(last(h).opt("labelFound")==true && last(h).opt("labelVisible")==false)
    }
    for(missingScenario in listOf(false,true)) setupCase("native-presence-$missingScenario") {
        val reads=mutableListOf<String>();val s=if(missingScenario)null else ReadyScenario(null)
        val h=SetupHarness(true,s){ReadyNode(true,reads)};timeout(failureOf{h.run()})
        check(last(h).opt("webReadyEvaluated")==true && last(h).opt("webReadyResult")==false)
        check(last(h).opt("nativeViewFound")==if(missingScenario)JSONObject.NULL else false)
        check(last(h).opt("attached")===JSONObject.NULL)
    }
    for(index in good.indices) setupCase("native-short-circuit-$index") {
        val values=good.toMutableList();values[index]=if(index<3)false else 0
        val reads=mutableListOf<String>();val s=ReadyScenario(ReadyView(values,reads))
        val h=SetupHarness(true,s){ReadyNode(true,reads)};timeout(failureOf{h.run()})
        val fields=listOf("attached","shown","windowFocus","width","height")
        check(reads==List(175){listOf("visible")+fields.take(index+1)}.flatten())
        for(j in fields.indices) check(last(h).opt(fields[j])==if(j<=index)values[j] else JSONObject.NULL)
        check(last(h).opt("webReadyResult")==false && last(h).opt("predicateResult")==false)
    }
    setupCase("ready-reads-once-without-extra-poll") {
        val reads=mutableListOf<String>();val s=ReadyScenario(ReadyView(good,reads));var queries=0
        val h=SetupHarness(true,s){queries++;ReadyNode(true,reads)};h.run()
        check(queries==1 && s.callbacks==1 && reads==listOf("visible","attached","shown","windowFocus","width","height"))
        check(h.summary()!!.opt("status")=="ready" && last(h).opt("predicateResult")==true)
    }
    setupCase("transient-missing-keeps-original-200ms-cadence") {
        val reads=mutableListOf<String>();var queries=0
        val h=SetupHarness(true,ReadyScenario(ReadyView(good,reads))){if(++queries==1)null else ReadyNode(true,reads)}
        h.run();check(queries==2 && h.summary()!!.opt("elapsedMs")==200L && last(h).opt("startedMs")==200L)
    }
    setupCase("lookup-original-exception-identity") {
        val original=AssertionError("synthetic lookup failure");val h=SetupHarness(true,null){throw original}
        check(failureOf{h.run()}===original && h.summary()!!.opt("status")=="failed")
        check(last(h).opt("labelFound")===JSONObject.NULL && last(h).opt("returnedMs")===JSONObject.NULL)
    }
    setupCase("native-callback-original-exception-identity") {
        val original=IllegalStateException("synthetic native failure");val reads=mutableListOf<String>()
        val h=SetupHarness(true,ReadyScenario(null,original)){ReadyNode(true,reads)}
        check(failureOf{h.run()}===original && last(h).opt("webReadyEvaluated")==true)
        check(last(h).opt("webReadyResult")===JSONObject.NULL && last(h).opt("returnedMs")===JSONObject.NULL)
    }
    setupCase("frozen-metadata-ignores-late-record-and-return") {
        val r=SetupHarness.SetupReadiness();r.begin();r.record{it.copy(labelFound=false)};r.returned(false);r.finish(false)
        val before=r.summary().toString();SystemClock.now+=500
        r.begin();r.record{it.copy(labelFound=true,webReadyResult=true)};r.returned(true);r.finish(true)
        check(r.summary().toString()==before)
        r.summary().optJSONObject("last")!!.put("labelFound",true);check(r.summary().toString()==before)
    }
    for(pass in listOf(false,true)) setupCase("opt-in-keeps-read-order-and-original-outcome-$pass") {
        fun run(optIn:Boolean):Triple<List<String>,Long,String?> {
            SystemClock.now=100;val reads=mutableListOf<String>();var queries=0
            val h=SetupHarness(optIn,ReadyScenario(ReadyView(good,reads))){queries++;ReadyNode(pass,reads)}
            val error=failureOf{h.run()};check((error==null)==pass)
            check((h.summary()!=null)==optIn && queries==if(pass)1 else 175)
            return Triple(reads.toList(),SystemClock.now,error?.message)
        }
        check(run(false)==run(true))
    }
    println("setupReadinessCases=$setupCases")
    var refreshCases=0
    for(arm in listOf(null,Controls.EnableRefreshArm.REFRESH,Controls.EnableRefreshArm.SNAPSHOT_ONLY)) {
        for(stage in listOf("clipboard_enable_onboarding","clipboard_focus_onboarding","paste_clipboard_tile","open_clipboard_panel")) {
            for(accepted in listOf(true,false)) {
                val node=Node(accepted,null);val obs=Observer(ready())
                val screen=GboardLanguageInventory.Screen(listOf(node),JSONObject().put("windowId",7))
                val aid=if(stage=="clipboard_focus_onboarding")64 else 16
                val error=failureOf { Controls(obs,arm).stage(screen,stage,aid) }
                val skip=arm==Controls.EnableRefreshArm.SNAPSHOT_ONLY && stage=="clipboard_enable_onboarding"
                check(node.actions==1 && node.refreshes==if(skip)0 else 1)
                check(obs.records==if(stage=="clipboard_enable_onboarding")1 else 0)
                check((error==null)==accepted)
                if(!accepted)check(error!!.message=="Panel action refused")
                val action=screen.receipt.optJSONObject("action")!!
                val freshness=action.optJSONObject("freshness")!!
                if(skip) check(freshness.opt("mode")=="snapshot_only" && !freshness.has("matched"))
                else check(freshness.opt("matched")==true && !freshness.has("mode"))
                check(action.has("refreshArm")== (arm!=null && stage=="clipboard_enable_onboarding"))
                refreshCases++
            }
        }
    }
    for(arm in listOf(Controls.EnableRefreshArm.REFRESH,Controls.EnableRefreshArm.SNAPSHOT_ONLY)) {
        for(bad in listOf("missing-observer","wrong-action")) {
            val node=Node(true,null);val screen=GboardLanguageInventory.Screen(listOf(node),JSONObject().put("windowId",7))
            val observer=if(bad=="missing-observer")null else Observer(ready())
            check(failureOf { Controls(observer,arm).stage(screen,"clipboard_enable_onboarding",if(bad=="wrong-action")64 else 16) }!=null)
            check(node.actions==0 && node.refreshes==0);refreshCases++
        }
        for(accepted in listOf(true,false)) {
            val obs=Observer(ready().put("status","timeout"),inFlight=AtomicBoolean(true))
            val node=Node(accepted,null);val screen=GboardLanguageInventory.Screen(listOf(node),JSONObject().put("windowId",7))
            var continued=false
            val error=failureOf { Controls(obs,arm).run(screen);continued=true }
            check(error!=null && !continued && obs.inFlight.get() && node.actions==1)
            check(error!!.message==if(accepted)"Post-enable work unresolved" else "Panel action refused")
            refreshCases++
        }
    }
    println("refreshCases=$refreshCases")

    var identityCases=0
    fun identityCase(name:String, block:()->Unit) { try { block() } catch(e:Throwable) { throw IllegalStateException(name,e) }; identityCases++ }
    fun screen(node:Node) = GboardLanguageInventory.Screen(listOf(node),JSONObject().put("windowId",7))
    for(same in listOf(false,true)) for(accepted in listOf(false,true)) identityCase("identity-$same-click-$accepted") {
        val focus=Node(true,null);val enable=Node(accepted,null,if(same)1 else 2)
        val f=screen(focus);val e=screen(enable);val obs=Observer(ready())
        val c=Controls(obs,Controls.EnableRefreshArm.IDENTITY_REFRESH)
        val error=failureOf{c.pair(f,e)}
        check((error==null)==accepted && focus.actions==1 && enable.actions==1)
        check(focus.refreshes==1 && enable.refreshes==1 && focus.copies==1 && focus.releases==1)
        check(obs.records==1 && c.cleanupObserved()==true)
        val identity=e.receipt.optJSONObject("action")!!.optJSONObject("focusIdentity")!!
        check(identity.opt("same")==same && identity.opt("captured")==true && identity.opt("focusAccepted")==true)
        check(!identity.has("fresh") && !identity.has("sourceNodeId"))
        if(!accepted)check(error!!.message=="Panel action refused")
    }
    for(mode in listOf("focus-false","focus-throw","between-throw","enable-throw","cleanup-throw","primary-and-cleanup")) identityCase(mode) {
        val original=IllegalArgumentException("original");val cleanup=IllegalArgumentException("cleanup")
        val focus=Node(mode!="focus-false",if(mode=="focus-throw")original else null)
        val enable=Node(mode!="primary-and-cleanup",if(mode=="enable-throw")original else null)
        if(mode in listOf("cleanup-throw","primary-and-cleanup"))focus.releaseFailure=cleanup
        val c=Controls(Observer(ready()),Controls.EnableRefreshArm.IDENTITY_REFRESH)
        val error=failureOf{c.pair(screen(focus),screen(enable)){if(mode=="between-throw")throw original}}
        check(error!=null && focus.copies==1 && focus.releases==1 && focus.actions==1)
        check(enable.actions==if(mode in listOf("focus-false","focus-throw","between-throw"))0 else 1)
        if(mode.endsWith("throw") && mode!="cleanup-throw")check(error===original)
        if(mode=="cleanup-throw")check(error===cleanup && c.cleanupObserved()==false)
        if(mode=="primary-and-cleanup")check(error!!.message=="Panel action refused" && error.suppressed.toList()==listOf(cleanup))
        if(mode=="focus-false")check(error!!.message=="Panel action refused")
    }
    for(accepted in listOf(false,true)) identityCase("observer-timeout-$accepted") {
        val focus=Node(true,null);val enable=Node(accepted,null)
        val obs=Observer(ready().put("status","timeout"),inFlight=AtomicBoolean(true))
        val c=Controls(obs,Controls.EnableRefreshArm.IDENTITY_REFRESH)
        val error=failureOf{c.pair(screen(focus),screen(enable))}
        check(error!!.message==if(accepted)"Post-enable work unresolved" else "Panel action refused")
        check(focus.releases==1 && enable.actions==1 && obs.inFlight.get() && c.cleanupObserved()==true)
    }
    for(mode in listOf("no-capture","no-focus-result","focus-false","duplicate-capture","duplicate-result","duplicate-compare","after-close")) identityCase(mode) {
        val n=Node(true,null)
        val i=Controls.FocusTargetIdentity<Node>({Node(it)},{a,b->a.equals(b)},{it.recycle()})
        if(mode!="no-capture")i.capture(n)
        if(mode !in listOf("no-capture","no-focus-result"))i.focusResult(mode!="focus-false")
        val error=failureOf {
            when(mode) {
                "duplicate-capture"->i.capture(n)
                "duplicate-result"->i.focusResult(true)
                "duplicate-compare"->{i.compare(n);i.compare(n)}
                "after-close"->{i.close();i.compare(n)}
                else->i.compare(n)
            }
        }
        check(error!=null);i.close();i.close()
        check(n.releases==if(mode=="no-capture")0 else 1)
    }
    identityCase("public-identity-window-difference") {
        val n=Node(true,null);val i=Controls.FocusTargetIdentity<Node>({Node(it)},{a,b->a.equals(b)},{it.recycle()})
        i.capture(n);i.focusResult(true);check(i.compare(Node(true,null,1,8)).opt("same")==false);i.close();check(n.releases==1)
    }
    identityCase("copy-failure-does-not-action-or-release-unowned") {
        val n=Node(true,null);val original=IllegalStateException("copy")
        val i=Controls.FocusTargetIdentity<Node>({throw original},{a,b->a.equals(b)},{it.recycle()})
        check(failureOf{i.capture(n)}===original);i.close();check(n.actions==0 && n.releases==0)
    }
    println("identityCases=$identityCases")
    var focusedCases=0
    fun focusedCase(name:String, block:()->Unit) { try { block() } catch(e:Throwable) { throw IllegalStateException(name,e) }; focusedCases++ }
    fun focusedScreen(focused:Boolean=true, accepted:Boolean=true, id:Int=2, window:Int=7):GboardLanguageInventory.Screen {
        val root=Node(true,null,0,window).apply { actionList=emptyList() }
        val target=Node(accepted,null,id,window).apply { isAccessibilityFocused=focused }
        val label=Node(true,null,3,window).apply { this.label="面板測試🙂"; actionList=listOf(Node.Action(64)); isAccessibilityFocused=false }
        val header=Node(true,null,4,window).apply { this.label="Clipboard" }
        val off=Node(true,null,5,window).apply { this.label="Turn off clipboard" }
        return GboardLanguageInventory.Screen(listOf(root,target,label,header,off),JSONObject().put("windowId",window),listOf(-1,0,1,0,0))
    }
    for(lag in listOf(false,true)) focusedCase("same-click-ancestor-async-$lag") {
        val c=Controls(null); val a=focusedScreen(false);val b=focusedScreen(true)
        c.screens.add(a);if(lag)c.screens.add(focusedScreen(false));c.screens.add(b)
        c.focusedPaste(setOf("面板測試🙂"))
        check(a.nodes[1].actionIds==listOf(64) && b.nodes[1].actionIds==listOf(16))
        check(a.nodes[2].actions==0 && b.nodes[2].actions==0 && c.captures==if(lag)3 else 2)
        check(a.nodes[1].copyAfterRefresh==1 && a.nodes[1].copies==1 && a.nodes[1].releases==1)
        check(c.focusedCopyReleased()==true)
    }
    for(mode in listOf("focus-false","identity-change","window-change","never-focused","missing-label","ambiguous","no-64","click-false","refresh-copy-cleanup-error")) focusedCase(mode) {
        val c=Controls(null); val a=focusedScreen(false,mode!="focus-false");val b=focusedScreen(mode!="never-focused",mode!="click-false",if(mode=="identity-change")8 else 2,if(mode=="window-change")8 else 7)
        if(mode=="missing-label")b.nodes[2].label=null
        if(mode=="ambiguous")b.nodes[4].label="面板測試🙂"
        if(mode=="no-64")a.nodes[1].actionList=listOf(Node.Action(16))
        if(mode=="refresh-copy-cleanup-error")a.nodes[1].releaseFailure=IllegalStateException("release")
        c.screens.addAll(listOf(a,b));val failure=failureOf { c.focusedPaste(setOf("面板測試🙂")) };check(failure!=null)
        check(a.nodes[1].actions==if(mode=="no-64")0 else 1)
        check(b.nodes[1].actions==if(mode in listOf("click-false","refresh-copy-cleanup-error"))1 else 0)
        check(a.nodes[2].actions==0 && b.nodes[2].actions==0)
        check(a.nodes[1].releases==if(mode=="no-64")0 else 1)
    }
    for(same in listOf(false,true))for(window in listOf(false,true))for(focus in listOf(false,true)) focusedCase("guard-$same-$window-$focus") {
        check((failureOf { Controls(null).requireFocusedPasteTarget(same,window,focus) }==null)==(same&&window&&focus))
    }
    focusedCase("refused-focus-primary-survives-copy-cleanup-error") {
        val c=Controls(null);val a=focusedScreen(false,false);a.nodes[1].releaseFailure=IllegalStateException("cleanup")
        c.screens.add(a);val failure=failureOf { c.focusedPaste(setOf("面板測試🙂")) }!!
        check(failure.message=="Panel action refused" && failure.suppressed.single()===a.nodes[1].releaseFailure)
        check(a.nodes[1].releases==1 && c.focusedCopyReleased()==false && a.nodes[1].actionIds==listOf(64))
    }
    println("focusedPasteCases=$focusedCases")

    var witnessCases=0
    fun witnessCase(block: () -> Unit) { block(); witnessCases++ }
    witnessCase {
        val s=FailureWitness.WitnessState(100)
        s.publish(true,"native",false,10);s.publish(false,"partial",false,20)
        val frozen=s.freeze();check(frozen.native=="native" && frozen.tree=="partial" && !frozen.treeDone)
        s.publish(false,"late-success",true,30);check(s.freeze()===frozen && !s.active(30))
    }
    for(now in listOf(100L,101L,10000L)) witnessCase {
        val s=FailureWitness.WitnessState(100);s.publish(true,"on-time",true,99)
        s.publish(false,"late",true,now);val r=s.freeze()
        check(r.nativeDone && !r.treeDone && r.tree==null && !s.active(now))
    }
    witnessCase {
        val s=FailureWitness.WitnessState(100);val r=s.freeze()
        check(r.native==null && r.tree==null && !r.nativeDone && !r.treeDone)
    }
    witnessCase {
        val s=FailureWitness.WitnessState(100);s.publish(false,"partial",false,10)
        s.publish(false,"complete",true,11);s.publish(true,"native",true,12)
        val r=s.freeze();check(r.tree=="complete" && r.nativeDone && r.treeDone)
    }
    witnessCase {
        val s=FailureWitness.WitnessState(100);val ready=CountDownLatch(1);val release=CountDownLatch(1)
        val worker=Thread { ready.countDown();release.await();s.publish(false,"late-thread",true,20) }
        worker.start();check(ready.await(1,TimeUnit.SECONDS));val r=s.freeze();release.countDown();worker.join(1000)
        check(!worker.isAlive && s.freeze()===r && r.tree==null)
    }
    for(kind in listOf("ok","extra","self")) witnessCase {
        val primary=AssertionError("original");val extra=IllegalStateException("diagnostic")
        val seen=failureOf { FailureWitness.rethrow(primary) {
            if(kind=="extra")throw extra
            if(kind=="self")throw primary
        } }
        check(seen===primary)
        check(primary.suppressed.toList()==if(kind=="extra")listOf(extra) else emptyList<Throwable>())
    }
    // The complete predicate actually used by the observer rejects caps, missing children,
    // null roots, absent/disabled window enumeration and query errors.
    witnessCase { check(FailureWitness.treeComplete(true,false,0,0,1,false)) }
    for(retrieve in listOf<Boolean?>(false,null)) witnessCase {
        check(!FailureWitness.treeComplete(retrieve,false,0,0,1,false))
    }
    for(kind in 0..4) witnessCase {
        check(!FailureWitness.treeComplete(true,kind==0,if(kind==1)1 else 0,
            if(kind==2)1 else 0,if(kind==3)0 else 1,kind==4))
    }
    println("setupFailureWitnessCases=$witnessCases")

    var classificationCases=0
    fun classificationCase(block: () -> Unit) { block(); classificationCases++ }
    for((input,expected) in listOf("android" to "android", "com.android.systemui" to "systemui",
        "com.android.permissioncontroller" to "permission_controller",
        "com.google.android.permissioncontroller" to "permission_controller")) classificationCase {
        check(FailureWitness.systemPackage(input)==expected)
    }
    for(input in listOf("androidx","com.android.systemui.extra"," android","Android","private.example")) classificationCase {
        check(FailureWitness.systemPackage(input)=="other")
    }
    classificationCase { check(FailureWitness.systemPackage(null)=="unknown") }
    classificationCase {
        val oversized=object : CharSequence {
            override val length=161
            override fun get(index:Int):Char=error("Must not read oversized input")
            override fun subSequence(startIndex:Int,endIndex:Int):CharSequence=error("Must not slice oversized input")
            override fun toString():String=error("Must not copy oversized input")
        }
        check(FailureWitness.systemPackage(oversized)=="oversize")
    }
    classificationCase { check(FailureWitness.systemPackage("x".repeat(160))=="other") }
    val keys=listOf("anrWait","anrClose","anrReport","permissionAllow","permissionDeny")
    val known=listOf("android:id/aerr_wait" to "anrWait", "android:id/aerr_close" to "anrClose",
        "android:id/aerr_report" to "anrReport") + listOf("com.android.permissioncontroller", "com.google.android.permissioncontroller").flatMap {
        listOf("$it:id/permission_allow_button" to "permissionAllow", "$it:id/permission_deny_button" to "permissionDeny") }
    fun classification(input:String?,status:String,matched:String?=null) {
        val result=FailureWitness.resourceClassification(input)
        check(result.opt("status")==status)
        for(key in keys)check(result.opt(key)==(key==matched))
        check(!result.has("id") && !result.has("text") && !result.has("package"))
        if(!input.isNullOrEmpty())check(!result.toString().contains(input))
        check(result.toString().length<200)
    }
    for((input,matched) in known) classificationCase { classification(input,"observed",matched) }
    for((input,_) in known) for(near in listOf("x$input", "$input.extra", input.uppercase())) classificationCase {
        classification(near,"observed")
    }
    for(input in listOf("com.google.android.permissioncontroller:id/permission_allow_one_time_button",
        "com.android.permissioncontroller:id/permission_allow_foreground_only_button",
        "com.android.permissioncontroller:id/permission_deny_and_dont_ask_again_button")) classificationCase {
        classification(input,"observed")
    }
    for(input in listOf(null,"")) classificationCase { classification(input,"missing") }
    classificationCase { classification("android:id/aerr_wait"+"private".repeat(1000),"oversize") }
    classificationCase { classification("x".repeat(160),"observed") }
    classificationCase { classification("private:id/credential_value","observed") }
    println("setupClassificationCases=$classificationCases")

    var lateCases=0
    fun lateCase(body:()->Unit) { body();lateCases++ }
    lateCase {
        val s=LateDeliveryState(100);check(s.deadline==2100L && s.lateAt==1600L)
        check(s.begin(0,101));check(s.publish(0,110,"first"))
        check(s.begin(2,102));check(s.publish(2,120,"panel"))
        check(s.begin(1,1600));check(s.publish(1,1690,"late"))
        val frozen=s.freeze();check(frozen==listOf("first","late","panel") && !s.uncertain())
        check(!s.publish(1,1700,"replacement"));s.unavailable(1700)
        check(s.freeze()==frozen && !s.uncertain())
    }
    for(slot in 0..2) lateCase {
        val s=LateDeliveryState(100);check(s.begin(slot,if(slot==1)1600 else 101))
        check(!s.publish(slot,2100,"expired"));val frozen=s.freeze();check(s.uncertain())
        check(!s.publish(slot,2200,"late return"));check(s.freeze()==frozen && s.uncertain())
    }
    lateCase { val s=LateDeliveryState(100);check(!s.begin(1,2100));check(s.freeze().all{it==null} && s.uncertain()) }
    lateCase { val s=LateDeliveryState(100);check(failureOf{s.begin(1,1599)}!=null) }
    lateCase {
        val s=LateDeliveryState(100);check(s.begin(0,101));check(failureOf{s.begin(0,102)}!=null)
        check(s.publish(0,103,"first"));check(!s.publish(0,104,"duplicate"));check(s.freeze()[0]=="first")
    }
    lateCase { val s=LateDeliveryState(100);check(!s.publish(0,101,"unrequested"));check(s.freeze()[0]==null) }
    for(bad in listOf("bad","x".repeat(4097))) lateCase {
        SystemClock.now=100;val s=LateDeliveryState(100);val c=LateCallback(s,0)
        c.receive(bad);check(c.done.count==0L && s.freeze()[0]==null && s.uncertain())
    }
    lateCase {
        SystemClock.now=100;val s=LateDeliveryState(100);val c=LateCallback(s,0)
        JSONObject.failSerialization=true
        try { c.receive("valid") } finally { JSONObject.failSerialization=false }
        check(c.done.count==0L && s.freeze()[0]==null && s.uncertain())
    }
    lateCase {
        SystemClock.now=100;val s=LateDeliveryState(100);val c=LateCallback(s,0)
        SystemClock.now=2100;c.receive("valid");check(c.done.count==0L && s.freeze()[0]==null && s.uncertain())
    }
    lateCase {
        SystemClock.now=100;val s=LateDeliveryState(100);val c=LateCallback(s,0)
        val frozen=s.freeze();SystemClock.now=120;c.receive("valid")
        check(s.freeze()==frozen && s.uncertain() && c.done.count==0L)
    }
    lateCase {
        SystemClock.now=100;val s=LateDeliveryState(100);val c=LateCallback(s,0)
        c.active.set(false);c.receive("valid");check(s.freeze()[0]==null && c.done.count==0L)
    }
    lateCase {
        SystemClock.now=100;val s=LateDeliveryState(100);val c=LateCallback(s,0)
        c.receive("valid");c.receive("bad");check(s.freeze()[0]!=null && c.done.count==0L)
    }
    lateCase {
        val s=LateDeliveryState(100);check(s.begin(2,101))
        check(failureOf{s.publish(2,102,"x".repeat(140*1024+1))}!=null)
        s.unavailable(102);check(s.freeze()[2]==null && s.uncertain())
    }
    println("lateDeliveryCases=$lateCases")



}
'''
    for placeholder, code in [('/* EXACT_GATE */', gate), ('/* EXACT_OMISSION */', omission), ('/* EXACT_OBSERVATION_POLICY */', observation_policy), ('/* EXACT_QUIESCENT */', quiescent),
                              ('/* EXACT_ACTION */', perform), ('/* EXACT_REFRESH_ENUM */', refresh_enum),
                              ('/* EXACT_REFRESH_POLICY */', refresh_policy),
                              ('/* EXACT_IDENTITY_CLASS */', identity_class),
                              ('/* EXACT_FOCUSED_FLOW */', focused_flow.replace('AccessibilityNodeInfo', 'Node')),
                              ('/* EXACT_FOCUSED_GUARD */', focused_guard),
                              ('/* EXACT_IDENTITY_SCOPE */', identity_scope.replace('AccessibilityNodeInfo', 'Node')), ('/* EXACT_PROGRESS */', progress),
                              ('/* EXACT_TRAVERSAL */', traversal), ('/* EXACT_SETUP */', setup),
                              ('/* EXACT_REVEAL */', reveal), ('/* EXACT_NATIVE_READY */', native_ready),
                              ('/* EXACT_WAIT */', wait), ('/* EXACT_WITNESS */', witness),
                              ('/* EXACT_PRESERVE */', preserve), ('/* EXACT_COMPLETE_TREE */', complete_tree),
                              ('/* EXACT_SYSTEM_PACKAGE */', system_package), ('/* EXACT_RESOURCE_CLASSIFICATION */', resource_classification),
                              ('/* EXACT_LATE_STATE */', late_state), ('/* EXACT_LATE_RECEIVE */', late_receive)]:
        assert harness.count(placeholder) == 1
        harness = harness.replace(placeholder, code)
    lib = args.compiler_lib.resolve()
    assert args.java.is_file() and lib.is_dir()
    assert len(list(lib.glob('kotlin-compiler-embeddable-*.jar'))) == 1
    stdlib = list(lib.glob('kotlin-stdlib-[0-9]*.jar'))
    assert len(stdlib) == 1
    with tempfile.TemporaryDirectory(prefix='gboard-enable-continuation-') as temp:
        d = Path(temp); source = d / 'GateHarness.kt'; source.write_text(harness)
        compile_args = [str(args.java), '-cp', str(lib / '*'), 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
                        '-no-stdlib', '-no-reflect', '-classpath', str(stdlib[0]),
                        '-d', str(d / 'classes'), str(source)]
        built = subprocess.run(compile_args, capture_output=True, text=True, timeout=60)
        if built.returncode:
            raise RuntimeError(built.stdout + built.stderr)
        result = subprocess.run([str(args.java), '-cp', str(d / 'classes') + ':' + str(stdlib[0]),
                                 'GateHarnessKt'], capture_output=True, text=True, timeout=15)
        if result.returncode:
            raise RuntimeError(result.stdout + result.stderr)
        assert result.stdout.strip() == 'continuationCases=87\nomissionCases=22\nprogressCases=12\nsetupReadinessCases=16\nrefreshCases=32\nidentityCases=21\nfocusedPasteCases=20\nsetupFailureWitnessCases=18\nsetupClassificationCases=48\nlateDeliveryCases=16', result.stdout
    print(json.dumps({'continuationCasesPassed': 87, 'omissionCasesPassed': 22, 'progressCasesPassed': 12, 'setupReadinessCasesPassed': 16, 'refreshCasesPassed': 32, 'identityCasesPassed': 21, 'focusedPasteCasesPassed': 20, 'setupFailureWitnessCasesPassed': 18, 'setupClassificationCasesPassed': 48,
                      'lateDeliveryCasesPassed': 16, 'compileExitCode': 0, 'executionExitCode': 0,
                      'extractedMethodsSha256': hashlib.sha256((gate + omission + observation_policy + quiescent + perform + progress + traversal + setup + reveal + native_ready + wait + refresh_enum + refresh_policy + identity_class + identity_scope + focused_flow + focused_guard + witness + preserve + complete_tree + system_package + resource_classification + late_state + late_receive).encode()).hexdigest(),
                      'androidRuntime': False, 'gradle': False, 'device': False,
                      'identityApiMappedToFakeNode': True}))


if __name__ == '__main__':
    main()
