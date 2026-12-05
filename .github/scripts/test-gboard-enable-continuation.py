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
    quiescent = method(observation, 'fun assertQuiescent()')
    perform = method(controls, 'private fun performRecordedAction(')
    harness = r'''
import java.util.concurrent.atomic.AtomicBoolean

class JSONObject {
    private val fields = linkedMapOf<String, Any?>()
    fun put(key: String, value: Any?): JSONObject { fields[key] = value; return this }
    fun opt(key: String): Any? = fields[key]
    fun optJSONObject(key: String): JSONObject? = fields[key] as? JSONObject
    fun has(key: String): Boolean = fields.containsKey(key)
    fun remove(key: String) { fields.remove(key) }
    fun getBoolean(key: String) = fields[key] as Boolean
    fun getInt(key: String) = fields[key] as Int
}
class JSONArray(val values: MutableList<Any?> = mutableListOf()) {
    constructor(items: Collection<*>) : this(items.toMutableList())
    fun put(value: Any?): JSONArray { values.add(value); return this }
}
object SystemClock { fun elapsedRealtime() = 100L; fun uptimeMillis() = 100L }
class Node(val accepted: Boolean, val actionFailure: Throwable?) {
    val isVisibleToUser = true; val isEnabled = true; val isAccessibilityFocused = true
    var actions = 0; var refreshes = 0
    fun refresh(): Boolean { refreshes++; return true }
    fun performAction(action: Int): Boolean {
        check(action == 16); actions++
        actionFailure?.let { throw it }; return accepted
    }
}
class GboardLanguageInventory {
    class Screen(val nodes: List<Node>, val receipt: JSONObject)
}
class Observer(var result: JSONObject?, var called: Boolean = true,
               val inFlight: AtomicBoolean = AtomicBoolean(false),
               val emissionFailure: Throwable? = null, val recordFailure: Throwable? = null) {
    var records = 0
    fun record(window: Int, sequence: Int, action: JSONObject,
               tree: (Int, Long, AtomicBoolean) -> JSONObject) {
        check(window == 7 && sequence == 3); records++
        recordFailure?.let { throw it }
    }
    /* EXACT_GATE */
    /* EXACT_QUIESCENT */
}
class Controls(private val enableObservation: Observer?) {
    private val pasteObservationWeb: Any? = null
    private val evidence = JSONObject().put("panelStageCount", 4)
    private fun isClipboardPanel() = true
    private fun identity(node: Node): Any = node
    private fun clipboardHeader(node: Node) = false
    private fun matches(node: Node, labels: Set<String>) = false
    private fun rejectedActionSnapshot(window: Int, deadline: Long, active: AtomicBoolean) = JSONObject()
    private fun recordPasteRefusal(screen: GboardLanguageInventory.Screen, action: JSONObject, original: Throwable) {
        error("Enable failure must never enter paste diagnostics")
    }
    /* EXACT_ACTION */
    fun run(screen: GboardLanguageInventory.Screen) = performRecordedAction(screen,
        "clipboard_enable_onboarding", setOf("Turn on Clipboard"), listOf(0), 0, 16, true)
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
}
'''
    for placeholder, code in [('/* EXACT_GATE */', gate), ('/* EXACT_QUIESCENT */', quiescent),
                              ('/* EXACT_ACTION */', perform)]:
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
        assert result.stdout.strip() == 'continuationCases=87', result.stdout
    print(json.dumps({'continuationCasesPassed': 87, 'compileExitCode': 0, 'executionExitCode': 0,
                      'extractedMethodsSha256': hashlib.sha256((gate + quiescent + perform).encode()).hexdigest(),
                      'androidRuntime': False, 'gradle': False, 'device': False}))


if __name__ == '__main__':
    main()
