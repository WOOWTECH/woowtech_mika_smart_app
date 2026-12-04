package com.wangzan101.mika.woowbot

import android.Manifest
import android.accessibilityservice.AccessibilityService
import android.app.Instrumentation
import android.app.UiAutomation
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Looper
import android.os.SystemClock
import android.view.WindowInsets
import android.view.accessibility.AccessibilityNodeInfo
import android.webkit.WebView
import androidx.lifecycle.Lifecycle
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger

/** One synthetic picker cancellation then Home/return. No granted-media preservation claim.
 * Seeded text is explicitly NOT keyboard input. No file selection, network, refocus or action retry.
 * Away states never evaluate the paused document. AX reads are bounded and non-atomic.
 */
internal class PlayNoticeInterruptionProbe(
    private val inst: Instrumentation, private val auto: UiAutomation,
    private val host: BotServiceActivity, private val view: WebView,
    private val sameViewOnMain: () -> Boolean, private val evaluate: (String) -> String?,
    private val activateTextarea: () -> Unit, private val returnToHost: () -> Unit,
) {
    private val context = inst.targetContext
    private val pkg = "io.woowtech.assistant.dev"
    private val origin = "https://web-entry-fixture.invalid"
    private val fileId = "__playNoticeFile"
    private val buttonId = "__playNoticeUploadButton"
    private val fileLabel = "合成選檔"
    private val nonce = UUID.randomUUID().toString()
    private val draft = "notice-interruption-草稿"
    private val pickers = setOf("com.android.documentsui", "com.google.android.documentsui")
    private val states = JSONArray()
    private val actions = JSONArray()
    private val noticeObservations = JSONArray()
    private val fileGeometry = JSONArray()
    private val cleanup = JSONObject().put("monitorRemoved", false).put("fixtureRemoved", false)
        .put("pickerAbsentAtExit", false).put("hostResumedAtExit", false)
    private val evidence = JSONObject().put("schema", 2).put("scenario", "notice-interruption")
        .put("pickerControl", "custom-upload-button").put("nativeFileInputLabelVerified", false)
        .put("fieldId", "composer").put("fieldKind", "textarea").put("orientation", "portrait")
        .put("status", "failed").put("phase", "admission").put("states", states).put("actions", actions)
        .put("noticeObservations", noticeObservations).put("fileGeometry", fileGeometry)
        .put("draftSeedMethod", "synthetic_document_seed").put("webTextInjection", true)
        .put("keyboardTypingVerified", false).put("manualConnections", 0).put("selectedFiles", 0)
        .put("mediaGrantActions", 0).put("captureGrantedPathTested", false).put("cleanup", cleanup)
    private var hostWindow = -1
    private var timeOrigin = 0.0
    private var fixtureAttempted = false
    private val pickerLaunches = AtomicInteger()
    private val returnLaunches = AtomicInteger()
    private val unexpectedLaunches = AtomicInteger()
    @Volatile private var returning = false
    @Volatile private var monitorError: String? = null

    fun run() {
        var primary: Throwable? = null
        var monitorAdded = false
        val monitor = object : Instrumentation.ActivityMonitor() {
            override fun onStartActivity(intent: Intent): Instrumentation.ActivityResult? {
                try {
                    when {
                        intent.action == Intent.ACTION_OPEN_DOCUMENT && intent.type == "text/plain" &&
                            intent.hasCategory(Intent.CATEGORY_OPENABLE) &&
                            !intent.getBooleanExtra(Intent.EXTRA_ALLOW_MULTIPLE, false) -> pickerLaunches.incrementAndGet()
                        returning && intent.component?.packageName == pkg &&
                            intent.component?.className == BotServiceActivity::class.java.name &&
                            intent.flags and Intent.FLAG_ACTIVITY_REORDER_TO_FRONT != 0 -> returnLaunches.incrementAndGet()
                        else -> unexpectedLaunches.incrementAndGet()
                    }
                } catch (failure: Throwable) { monitorError = failure.javaClass.simpleName.take(64) }
                return null // Observe the real system picker; never intercept it.
            }
        }
        try {
            val args = InstrumentationRegistry.getArguments()
            check(args.getString("observePlayNoticeInterruption") == "true" &&
                args.getString("playNoticeFreshEmulator") == "true" && args.getString("playNoticeFontScale") == "1.0")
            check(args.getString("observeExistingTalkBack") == "true")
            check(args.getString("class") == "com.wangzan101.mika.woowbot.BotWebExistingTalkBackDeviceTest#playLoginNoticePickerCancelAndHomeReturnPreserveDraft")
            check(BuildConfig.DEBUG && BuildConfig.PLAY_EDITION && context.packageName == pkg)
            check(Build.VERSION.SDK_INT == 35 && Build.HARDWARE in setOf("ranchu", "goldfish"))
            check(Looper.myLooper() != Looper.getMainLooper())
            check(inst.getUiAutomation(UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES) === auto)
            check(BotServiceActivity.debugWebFixture != null)
            val initial = state("initial")
            val native = initial.getJSONObject("native")
            check(native.getBoolean("resumed") && native.getDouble("fontScale") == 1.0 && native.getBoolean("portrait"))
            evidence.put("fontScale", 1.0)
            val dom = initial.getJSONObject("dom")
            check(dom.getBoolean("synthetic") && dom.getBoolean("emptyFields") && dom.getBoolean("fixtureAbsent"))
            timeOrigin = dom.getDouble("timeOrigin")
            hostWindow = native.getInt("windowId"); check(hostWindow >= 0)
            inst.addMonitor(monitor); monitorAdded = true

            evidence.put("phase", "notice-admission")
            noticePresent("initial")
            evidence.put("phase", "synthetic-setup")
            fixtureAttempted = true
            check(evaluate("""(()=>{if(location.origin!==${JSONObject.quote(origin)}||document.title!=='輸入測試'||
                document.querySelector('#composer').value!==''||document.querySelector('#editor').textContent!==''||
                window.__playNoticeInterruption!==undefined||document.getElementById('$fileId')||
                document.getElementById('$buttonId'))return false;
                const s={nonce:${JSONObject.quote(nonce)},changes:0,cancels:0,uploadClicks:0,
                    trustedUploadClick:false,activeUploadGesture:false};window.__playNoticeInterruption=s;
                const f=document.createElement('input');f.id='$fileId';f.type='file';f.accept='text/plain';
                f.hidden=true;
                const b=document.createElement('button');b.id='$buttonId';b.type='button';
                b.textContent=${JSONObject.quote(fileLabel)};
                b.style.cssText='position:fixed;right:4px;bottom:4px;width:120px;height:40px;z-index:10';
                b.onclick=e=>{s.uploadClicks++;s.trustedUploadClick=e.isTrusted;
                    s.activeUploadGesture=navigator.userActivation.isActive;
                    if(s.uploadClicks===1&&s.trustedUploadClick&&s.activeUploadGesture)f.click();};
                f.addEventListener('change',()=>s.changes++);f.addEventListener('cancel',()=>s.cancels++);
                document.body.append(f,b);document.querySelector('#composer').value=${JSONObject.quote(draft)};return true})()""".trimIndent()) == "true")
            checkedState("seeded")
            observeFileGeometry("seeded")
            evidence.put("phase", "ime-admission")
            activateTextarea()
            await("IME not visible") { nativeState().getBoolean("imeVisible") }
            val imeState = checkedState("imeShown")
            val ime = imeState.getJSONObject("native")
            check(ime.getBoolean("imeKnown") && ime.getBoolean("imeVisible") && ime.getBoolean("viewFocused"))
            check(imeState.getJSONObject("dom").getBoolean("activeField") &&
                imeState.getJSONObject("dom").getBoolean("documentFocused"))
            noticePresent("imeShown") // Native labels plus a separate same-host IME snapshot.

            evidence.put("phase", "picker-open")
            observeFileGeometry("beforePicker")
            withHostTree(includeDocument = true, ready = { nodes -> matches(nodes, fileLabel).isNotEmpty() }) { nodes, _ ->
                val sources = matches(nodes, fileLabel)
                check(sources.size == 1) { "Ambiguous synthetic upload button" }
                val target = nodes[sources.single()]
                check(target.className?.toString() == "android.widget.Button" &&
                    WebFocusNodeLabels.ownLabel(target, fileLabel) &&
                    target.actionList.any { it.id == AccessibilityNodeInfo.ACTION_CLICK })
                check(target.isEnabled && target.isVisibleToUser && target.windowId == hostWindow && target.packageName?.toString() == pkg)
                evidence.put("uploadButtonTarget", JSONObject().put("windowId", target.windowId)
                    .put("packageMatches", true).put("actionIndex", sources.single()).put("sourceIndices", JSONArray(sources))
                    .put("class", "android.widget.Button").put("ownLabelMatches", true)
                    .put("nodeCount", nodes.size).put("visible", target.isVisibleToUser).put("enabled", target.isEnabled)
                    .put("actionSupported", target.actionList.any { it.id == AccessibilityNodeInfo.ACTION_CLICK }))
                action("uploadButtonClick", AccessibilityNodeInfo.ACTION_CLICK) { target.performAction(AccessibilityNodeInfo.ACTION_CLICK) }
            }
            await("Actual system picker not observed") {
                val active = activeWindow()
                active.getBoolean("pickerPackage") && active.getInt("windowId") >= 0 &&
                    active.getInt("windowId") != hostWindow && !nativeState().getBoolean("resumed")
            }
            state("pickerOpen", withDom = false)
            check(pickerLaunches.get() == 1 && unexpectedLaunches.get() == 0 && monitorError == null)

            evidence.put("phase", "picker-cancel")
            action("pickerBack", AccessibilityService.GLOBAL_ACTION_BACK) {
                auto.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK)
            }
            awaitHost()
            // Native return/files.length==0 alone is insufficient. Observe the real
            // HTML cancellation boundary; absent/duplicate events remain failures.
            val cancelStarted = SystemClock.elapsedRealtime()
            var cancelPolls = 0
            await("HTML file input cancel event not delivered exactly once") {
                cancelPolls++
                val encoded = evaluate("""JSON.stringify((()=>{const s=window.__playNoticeInterruption,
                    f=document.getElementById('$fileId');return {valid:location.origin===${JSONObject.quote(origin)}&&
                    performance.timeOrigin===$timeOrigin&&!!s&&s.nonce===${JSONObject.quote(nonce)}&&!!f&&
                    f.files.length===0&&s.changes===0,count:s?s.cancels:null}})())""".trimIndent())
                val observed = JSONObject(JSONTokener(checkNotNull(encoded)).nextValue() as String)
                evidence.put("cancelBoundary", JSONObject().put("polls", cancelPolls).put("last", observed)
                    .put("elapsedMs", SystemClock.elapsedRealtime() - cancelStarted).put("waitBudgetMs", 12_000))
                check(observed.getBoolean("valid"))
                val count = observed.get("count")
                check(count is Number && count.toDouble() == count.toInt().toDouble() && count.toInt() in 0..1)
                count.toInt() == 1
            }
            checkedState("pickerCancelled")
            evidence.put("phase", "home")
            action("home", AccessibilityService.GLOBAL_ACTION_HOME) {
                auto.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME)
            }
            await("Home did not leave the host") {
                val active = activeWindow()
                !nativeState().getBoolean("resumed") && active.getBoolean("present") &&
                    active.getInt("windowId") >= 0 && !active.getBoolean("hostPackage") && !active.getBoolean("pickerPackage")
            }
            state("homeAway", withDom = false)
            evidence.put("phase", "home-return")
            returning = true
            val launch = JSONObject().put("name", "returnToHost").put("attempts", 1).put("elapsedRealtime", SystemClock.elapsedRealtime())
            actions.put(launch)
            returnToHost(); launch.put("returned", true)
            awaitHost(); returning = false
            checkedState("homeReturned")
            check(pickerLaunches.get() == 1 && returnLaunches.get() == 1 && unexpectedLaunches.get() == 0 && monitorError == null)
            evidence.put("sameWebView", true).put("sameDocument", true).put("draftPreserved", true)
                .put("pickerCancellationVerified", true).put("homeReturnVerified", true).put("phase", "complete")
        } catch (failure: Throwable) {
            primary = failure
            evidence.put("errorType", failure.javaClass.simpleName)
        } finally {
            returning = false
            val errors = JSONArray(); cleanup.put("errors", errors)
            fun attempt(step: String, block: () -> Unit) {
                try { block() } catch (failure: Throwable) {
                    errors.put(JSONObject().put("step", step).put("errorType", failure.javaClass.simpleName))
                    val original = primary
                    if (original == null) primary = failure else if (original !== failure) original.addSuppressed(failure)
                }
            }
            // No second Back/Home/return action on failure. Wrapper @After closes the
            // Activity/profile independently; any still-open picker remains a cleanup failure.
            attempt("host-state") {
                val active = activeWindow(); val native = nativeState()
                cleanup.put("pickerAbsentAtExit", active.getBoolean("present") && !active.getBoolean("pickerPackage"))
                    .put("hostResumedAtExit", native.getBoolean("resumed") && active.getBoolean("hostPackage"))
                check(cleanup.getBoolean("pickerAbsentAtExit") && cleanup.getBoolean("hostResumedAtExit"))
            }
            if (fixtureAttempted) attempt("synthetic-fixture") {
                check(cleanup.getBoolean("hostResumedAtExit"))
                check(evaluate("""(()=>{const s=window.__playNoticeInterruption,f=document.getElementById('$fileId'),
                    b=document.getElementById('$buttonId');
                    if(location.origin!==${JSONObject.quote(origin)}||performance.timeOrigin!==$timeOrigin||
                    !s||s.nonce!==${JSONObject.quote(nonce)}||!f||f.type!=='file'||f.files.length!==0||!b)return false;
                    b.onclick=null;b.remove();f.remove();delete window.__playNoticeInterruption;
                    return !document.getElementById('$fileId')&&!document.getElementById('$buttonId')&&
                    window.__playNoticeInterruption===undefined})()""".trimIndent()) == "true")
                cleanup.put("fixtureRemoved", true)
            }
            if (monitorAdded) attempt("monitor") { inst.removeMonitor(monitor); cleanup.put("monitorRemoved", true) }
            attempt("launch-observer") { check(monitorError == null && unexpectedLaunches.get() == 0) }
            evidence.put("pickerLaunches", pickerLaunches.get()).put("returnLaunches", returnLaunches.get())
                .put("unexpectedLaunches", unexpectedLaunches.get()).put("activityMonitorScope", "instrumented_app_startActivity")
            monitorError?.let { evidence.put("monitorErrorType", it) }
            evidence.put("status", if (primary == null) "passed" else "failed")
            attempt("receipt") {
                val encoded = evidence.toString()
                check(encoded.toByteArray(Charsets.UTF_8).size <= 32 * 1024) { "Interruption receipt cap" }
                inst.sendStatus(2, Bundle().apply { putString("play_notice_interruption_result", encoded) })
            }
        }
        primary?.let { throw it }
    }

    private fun observeFileGeometry(phase: String) {
        check(nativeState().getBoolean("resumed"))
        val encoded = evaluate("""JSON.stringify((()=>{const f=document.getElementById('$buttonId'),
            s=window.__playNoticeInterruption;if(location.origin!==${JSONObject.quote(origin)}||
            performance.timeOrigin!==$timeOrigin||!f||!s||s.nonce!==${JSONObject.quote(nonce)})return {valid:false};
            const r=f.getBoundingClientRect(),v=window.visualViewport,c=getComputedStyle(f),
            x=(r.left+r.right)/2,y=(r.top+r.bottom)/2,h=document.elementFromPoint(x,y);
            return {valid:true,phase:${JSONObject.quote(phase)},typeIsButton:f.type==='button',
            labelMatches:f.textContent===${JSONObject.quote(fileLabel)},
            connected:f.isConnected,hidden:f.hidden,disabled:f.disabled,display:c.display,visibility:c.visibility,
            rect:{left:r.left,top:r.top,right:r.right,bottom:r.bottom,width:r.width,height:r.height},
            visual:v?{left:v.offsetLeft,top:v.offsetTop,width:v.width,height:v.height,scale:v.scale}:null,
            innerWidth,innerHeight,scrollX,scrollY,centerHitsInput:h===f,
            intersectsVisual:!!v&&r.right>v.offsetLeft&&r.left<v.offsetLeft+v.width&&
            r.bottom>v.offsetTop&&r.top<v.offsetTop+v.height}})())""".trimIndent())
        val row = JSONObject(JSONTokener(checkNotNull(encoded)).nextValue() as String)
        check(row.getBoolean("valid")); fileGeometry.put(row)
    }

    private fun nativeState(): JSONObject {
        var result: JSONObject? = null
        inst.runOnMainSync {
            val node = AccessibilityNodeInfo(view)
            try {
                val insets = view.rootWindowInsets
                result = JSONObject().put("windowId", node.windowId).put("width", view.width).put("height", view.height)
                    .put("sameWebView", sameViewOnMain()).put("attached", view.isAttachedToWindow).put("shown", view.isShown)
                    .put("viewFocused", view.hasFocus()).put("windowFocused", view.hasWindowFocus())
                    .put("resumed", host.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED))
                    .put("hostDestroyed", host.isDestroyed).put("imeKnown", insets != null)
                    .put("imeVisible", insets?.isVisible(WindowInsets.Type.ime()) == true)
                    .put("fontScale", view.resources.configuration.fontScale.toDouble())
                    .put("portrait", view.resources.configuration.orientation == Configuration.ORIENTATION_PORTRAIT)
                    .put("cameraGranted", context.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED)
                    .put("microphoneGranted", context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED)
            } finally { node.recycle() }
        }
        return checkNotNull(result)
    }

    private fun activeWindow(): JSONObject {
        val node = auto.rootInActiveWindow
        try {
            val owner = node?.packageName?.toString()
            return JSONObject().put("present", node != null).put("windowId", node?.windowId ?: -1)
                .put("hostPackage", owner == pkg).put("pickerPackage", owner in pickers)
        } finally { node?.recycle() }
    }

    private fun state(name: String, withDom: Boolean = true): JSONObject {
        val native = nativeState()
        val row = JSONObject().put("name", name).put("elapsedRealtime", SystemClock.elapsedRealtime())
            .put("native", native).put("activeWindow", activeWindow()).put("domObserved", withDom)
        states.put(row)
        check(native.getBoolean("sameWebView") && !native.getBoolean("hostDestroyed"))
        check(!native.getBoolean("cameraGranted") && !native.getBoolean("microphoneGranted"))
        if (withDom) {
            check(native.getBoolean("resumed"))
            val encoded = evaluate("""JSON.stringify((()=>{const a=document.querySelector('#composer'),b=document.querySelector('#editor'),
                s=window.__playNoticeInterruption,f=document.getElementById('$fileId'),upload=document.getElementById('$buttonId');return {
                synthetic:location.origin===${JSONObject.quote(origin)}&&document.title==='輸入測試',timeOrigin:performance.timeOrigin,
                fixturePresent:!!s&&!!f&&!!upload,fixtureAbsent:s===undefined&&f===null&&upload===null,nonceMatches:!!s&&s.nonce===${JSONObject.quote(nonce)},
                emptyFields:a.value===''&&b.textContent==='',draftMatches:a.value===${JSONObject.quote(draft)},
                otherFieldEmpty:b.textContent==='',eventCount:window.events.length,submitCount:window.submitCount,buttonCount:window.buttonCount,
                selectionStart:a.selectionStart,selectionEnd:a.selectionEnd,activeField:document.activeElement===a,documentFocused:document.hasFocus(),
                fileCount:f?f.files.length:${if (name == "initial") "0" else "null"},
                fileChangeCount:s?s.changes:${if (name == "initial") "0" else "null"},
                uploadClicks:s?s.uploadClicks:0,trustedUploadClick:!!s&&s.trustedUploadClick,
                activeUploadGesture:!!s&&s.activeUploadGesture,
                fileCancelCount:s?s.cancels:${if (name == "initial") "0" else "null"}}})())""".trimIndent())
            row.put("dom", JSONObject(JSONTokener(checkNotNull(encoded)).nextValue() as String))
        }
        return row
    }

    private fun checkedState(name: String): JSONObject {
        val row = state(name); val native = row.getJSONObject("native"); val dom = row.getJSONObject("dom")
        check(native.getInt("windowId") == hostWindow && native.getBoolean("attached") && native.getBoolean("shown") &&
            native.getBoolean("windowFocused") && native.getInt("width") > 0 && native.getInt("height") > 0)
        check(dom.getBoolean("synthetic") && dom.getBoolean("fixturePresent") && dom.getBoolean("nonceMatches") &&
            dom.getDouble("timeOrigin") == timeOrigin && dom.getBoolean("draftMatches") && dom.getBoolean("otherFieldEmpty"))
        check(dom.getInt("eventCount") == 0 && dom.getInt("submitCount") == 0 && dom.getInt("buttonCount") == 0 &&
            dom.getInt("fileCount") == 0 && dom.getInt("fileChangeCount") == 0 &&
            dom.getInt("fileCancelCount") == if (name in setOf("pickerCancelled", "homeReturned")) 1 else 0)
        val afterPicker = name in setOf("pickerCancelled", "homeReturned")
        check(dom.getInt("uploadClicks") == if (afterPicker) 1 else 0)
        check(dom.getBoolean("trustedUploadClick") == afterPicker && dom.getBoolean("activeUploadGesture") == afterPicker)
        return row
    }

    private fun action(name: String, id: Int, execute: () -> Boolean) {
        val record = JSONObject().put("name", name).put("actionId", id).put("attempts", 1)
            .put("elapsedRealtime", SystemClock.elapsedRealtime()); actions.put(record)
        val accepted = execute(); record.put("accepted", accepted)
        check(accepted) { "Single interruption action refused: $name" }
    }

    private fun await(message: String, condition: () -> Boolean) {
        val deadline = SystemClock.elapsedRealtime() + 12_000
        while (SystemClock.elapsedRealtime() < deadline) {
            if (condition()) return
            SystemClock.sleep(100)
        }
        throw AssertionError(message)
    }

    private fun awaitHost() = await("Original host did not resume") {
        val active = activeWindow(); val native = nativeState()
        active.getBoolean("hostPackage") && active.getInt("windowId") == hostWindow &&
            native.getBoolean("resumed") && native.getBoolean("windowFocused") && native.getBoolean("sameWebView")
    }

    private fun matches(nodes: List<AccessibilityNodeInfo>, label: String) = nodes.indices.filter {
        val node = nodes[it]
        node.packageName?.toString() == pkg && node.isVisibleToUser &&
            Rect().also(node::getBoundsInScreen).let { r -> !r.isEmpty } && WebFocusNodeLabels.matches(node, label)
    }

    private fun noticePresent(phase: String) {
        val labels = listOf(R.string.bot_web_browser_option_help, R.string.bot_web_login_prompt,
            R.string.bot_web_open_service_in_browser).map(context::getString)
        withHostTree(false, { nodes -> labels.all { matches(nodes, it).isNotEmpty() } }) { nodes, _ ->
            check(labels.all { matches(nodes, it).size == 1 }) { "Ambiguous native notice" }
            val native = nativeState()
            noticeObservations.put(JSONObject().put("phase", phase).put("elapsedRealtime", SystemClock.elapsedRealtime())
                .put("windowId", hostWindow).put("nodeCount", nodes.size).put("complete", true).put("atomic", false)
                .put("helpCount", matches(nodes, labels[0]).size).put("tailCount", matches(nodes, labels[1]).size)
                .put("browserCount", matches(nodes, labels[2]).size).put("labelsVisible", true).put("native", native))
            check(native.getInt("windowId") == hostWindow && native.getBoolean("sameWebView") && native.getBoolean("resumed"))
            if (phase == "imeShown") check(native.getBoolean("imeKnown") && native.getBoolean("imeVisible") &&
                native.getBoolean("viewFocused") && native.getBoolean("windowFocused"))
        }
    }

    private class Incomplete : RuntimeException()
    private fun withHostTree(includeDocument: Boolean, ready: (List<AccessibilityNodeInfo>) -> Boolean,
        use: (List<AccessibilityNodeInfo>, List<Int>) -> Unit) {
        val deadline = SystemClock.elapsedRealtime() + 12_000
        var polls = 0
        while (SystemClock.elapsedRealtime() < deadline) {
            polls++
            val root = auto.rootInActiveWindow
            val nodes = mutableListOf<AccessibilityNodeInfo>(); val parents = mutableListOf<Int>()
            try {
                if (root != null && root.packageName?.toString() == pkg && root.windowId == hostWindow) {
                    fun visit(node: AccessibilityNodeInfo, parent: Int, depth: Int) {
                        check(nodes.size < 256 && depth <= 32 && SystemClock.elapsedRealtime() < deadline) { "Interruption tree cap" }
                        check(node.windowId == hostWindow)
                        val index = nodes.size; nodes += AccessibilityNodeInfo.obtain(node); parents += parent
                        if (node.packageName?.toString() != pkg || (!includeDocument && node.className?.toString() == "android.webkit.WebView")) return
                        for (i in 0 until node.childCount) {
                            val child = node.getChild(i) ?: throw Incomplete()
                            try { visit(child, index, depth + 1) } finally { child.recycle() }
                        }
                    }
                    visit(root, -1, 0)
                    val tree = JSONObject().put("polls", polls).put("nodeCount", nodes.size)
                        .put("windowId", hostWindow).put("includeDocument", includeDocument).put("complete", true)
                    if (includeDocument) {
                        // Diagnostic only: fixed synthetic labels, no page/user text. A bounded
                        // snapshot never supplies a fallback target or retries a refused action.
                        val rows = JSONArray()
                        nodes.take(64).forEachIndexed { index, node ->
                            val rect = Rect().also(node::getBoundsInScreen)
                            rows.put(JSONObject().put("index", index).put("parent", parents[index])
                                .put("class", node.className?.toString()?.take(96))
                                .put("packageMatches", node.packageName?.toString() == pkg)
                                .put("windowMatches", node.windowId == hostWindow)
                                .put("visible", node.isVisibleToUser).put("enabled", node.isEnabled)
                                .put("click", node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_CLICK })
                                .put("ownFileLabel", WebFocusNodeLabels.ownLabel(node, fileLabel))
                                .put("linkedFileLabel", WebFocusNodeLabels.matches(node, fileLabel))
                                .put("textLength", node.text?.length ?: 0).put("descriptionLength", node.contentDescription?.length ?: 0)
                                .put("bounds", JSONArray(listOf(rect.left, rect.top, rect.right, rect.bottom))))
                        }
                        tree.put("nodes", rows).put("diagnosticTruncated", nodes.size > 64)
                    }
                    evidence.put("lastHostTree", tree)
                    if (ready(nodes)) { use(nodes, parents); return }
                }
            } catch (_: Incomplete) {
                // Readiness polling only; never resend a performed action.
            } finally { nodes.forEach { it.recycle() }; root?.recycle() }
            SystemClock.sleep(100)
        }
        throw AssertionError("Interruption host tree unavailable")
    }
}
