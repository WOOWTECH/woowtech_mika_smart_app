package com.wangzan101.mika.woowbot

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.app.Activity
import android.app.Application
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.Bundle
import android.os.SystemClock
import android.os.Parcel
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.accessibility.AccessibilityNodeInfo
import android.webkit.WebResourceResponse
import android.webkit.PermissionRequest
import android.webkit.WebView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.webkit.WebViewFeature
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayInputStream
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/** Requires the PRODUCT host lifecycle wiring; never installs a test bridge or replaces WebViewClient.
 * Fixture is local, but native consent, system chooser, proxy and cross-test-APK URI grants are real.
 */
@RunWith(AndroidJUnit4::class)
class BotWebShareHostDeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val ctx = inst.targetContext
    private val origin = "https://web-entry-fixture.invalid"
    private var service: BotService? = null
    private var scenario: ActivityScenario<BotServiceActivity>? = null
    private lateinit var host: BotServiceActivity
    private lateinit var view: WebView
    private val receipts = LinkedBlockingQueue<Intent>()
    private var registered = false
    private var originalServiceInfo: AccessibilityServiceInfo? = null
    private val leases = mutableSetOf<String>()
    private val injectedMediaGrants = mutableListOf<Pair<MutableSet<WebView>,WebView>>()
    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) { receipts.offer(intent) }
    }
    private val csv = "name,value\r\n台灣,42\r\n".repeat(4000).toByteArray() // > 64KiB: at least 3 ACKed chunks
    private val png = Base64.getDecoder().decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a0p8AAAAASUVORK5CYII=")
    private val page = """<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Website share fixture</title>
        <button id="share" style="margin:24px;width:220px;height:80px">Share fixture</button>
        <button id="route" style="display:none;margin:24px;width:220px;height:80px">Open route B</button>
        <script>
        window.shareResult='idle'; window.choosingCount=0; window.shareInput={text:'Synthetic text',url:'https://example.invalid/shared'};
        const native = window.__pocoWebShareNative;
        if (native) {
          native.addEventListener('message',e=>{try {const m=JSON.parse(e.data);if(m.op==='bound')window.epoch=m.epoch;if(m.op==='choosing')window.choosingCount++;}catch(_){}});
        }
        document.querySelector('#share').onclick=()=>{
          window.shareResult='pending'; navigator.share(window.shareInput).then(()=>window.shareResult='resolved',e=>window.shareResult=e.name);
        };
        document.querySelector('#route').onclick=e=>{
          window.routeClick={trusted:e.isTrusted,active:navigator.userActivation.isActive};
          history.replaceState({fixture:'A'},'', '/route-a'); history.pushState({fixture:'B'},'', '/route-b');
        };
        addEventListener('message',e=>{if(e.data && e.data.fixture) window.frameResult=e.data.fixture;});
        </script>""".trimIndent()

    @Before fun setup() {
        val automation = inst.uiAutomation
        val info = automation.serviceInfo
        // API35/36 default to REPORT_VIEW_IDS; explicitly retain it even if another test changed flags.
        // Copy before mutation so teardown restores all original service metadata, including on failure.
        val parcel = Parcel.obtain()
        try {
            info.writeToParcel(parcel,0); parcel.setDataPosition(0)
            originalServiceInfo = AccessibilityServiceInfo.CREATOR.createFromParcel(parcel)
        } finally { parcel.recycle() }
        info.flags = info.flags or AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS
        automation.serviceInfo = info
        assertTrue("native resource IDs enabled",automation.serviceInfo.flags and AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS != 0)
        assertEquals("io.woowtech.agent.pocomediaqa",ctx.packageName)
        assertEquals(ctx.packageName + ".test",inst.context.packageName)
        assertNotEquals("receiver APK must have a separate UID",ctx.applicationInfo.uid,inst.context.applicationInfo.uid)
        var supported = false
        inst.runOnMainSync { supported = BotServices.supportsIsolation() &&
            WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT) &&
            WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER) }
        assertTrue("Required WebView features unavailable",supported)
        ctx.registerReceiver(receiver,IntentFilter("webshare.test.RECEIVED"),Context.RECEIVER_EXPORTED)
        registered = true
        BotServiceActivity.debugWebFixture = { WebResourceResponse("text/html","UTF-8",ByteArrayInputStream(page.toByteArray())) }
        val created = BotServices.registry(ctx).add("Website share regression",origin); service = created
        scenario = ActivityScenario.launch(BotServiceActivity.intent(ctx,created.id))
        waitFor("real product WebView") {
            var found: WebView? = null
            scenario!!.onActivity { host = it; found = find(it.window.decorView) }
            found?.also { view = it } != null
        }
        ready() // waits for host revealed/eligible + actual document-start handshake
    }
    @After fun cleanup() {
        try { cleanupResources() }
        finally { originalServiceInfo?.let { inst.uiAutomation.serviceInfo = it }; originalServiceInfo = null }
    }
    private fun cleanupResources() {
        clearNativeMediaPrecondition()
        inst.runOnMainSync { BotWebShareChooser.entries.values.mapNotNull { it.owner }.toList().forEach { it.finishChoice(false) } }
        scenario?.close()
        BotServiceActivity.debugWebFixture = null
        service?.let { runCatching { BotServices.registry(ctx).remove(it.id) } }
        if (registered) ctx.unregisterReceiver(receiver)
        val done = CountDownLatch(1)
        BotWebShareFiles.worker.execute {
            leases.forEach { runCatching { BotWebShareFiles.store(ctx).discard(it) } }; done.countDown()
        }
        assertTrue("cleanup worker",done.await(15,TimeUnit.SECONDS))
    }
    private fun find(v: View): WebView? = when (v) {
        is WebView -> v
        is ViewGroup -> (0 until v.childCount).firstNotNullOfOrNull { find(v.getChildAt(it)) }
        else -> null
    }
    private fun js(code: String): String? {
        val done = CountDownLatch(1); var result: String? = null
        inst.runOnMainSync { view.evaluateJavascript(code) { result=it; done.countDown() } }
        assertTrue("JS response",done.await(15,TimeUnit.SECONDS)); return result
    }
    private fun waitFor(reason: String, timeout: Long = 35_000, condition: () -> Boolean) {
        val until=SystemClock.elapsedRealtime()+timeout
        while (SystemClock.elapsedRealtime()<until) { if(condition()) return; SystemClock.sleep(100) }
        throw AssertionError("Timed out: $reason")
    }
    private fun ready() = waitFor("product share bridge visible and bound") {
        js("document.title==='Website share fixture' && typeof __pocoWebShareBind==='function' && navigator.canShare({text:'ready'}) && !!window.epoch") == "true"
    }
    private fun tapShare() = tapButton("share")
    private fun tapButton(id: String) {
        ready()
        val rect=JSONArray(js("JSON.stringify((()=>{const r=document.getElementById(${JSONObject.quote(id)}).getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]})())")?.let {
            org.json.JSONTokener(it).nextValue() as String
        })
        val xy=IntArray(2); var scale=1f
        inst.runOnMainSync { view.getLocationOnScreen(xy); scale=view.resources.displayMetrics.density }
        val x=xy[0]+rect.getDouble(0).toFloat()*scale; val y=xy[1]+rect.getDouble(1).toFloat()*scale
        val at=SystemClock.uptimeMillis()
        // Short obtain() defaults to SOURCE_CLASS_POINTER; declare a touchscreen for this fixture.
        val down=MotionEvent.obtain(at,at,MotionEvent.ACTION_DOWN,x,y,0).apply { source=InputDevice.SOURCE_TOUCHSCREEN }
        val up=MotionEvent.obtain(at,at+80,MotionEvent.ACTION_UP,x,y,0).apply { source=InputDevice.SOURCE_TOUCHSCREEN }
        try { assertTrue(inst.uiAutomation.injectInputEvent(down,true)); assertTrue(inst.uiAutomation.injectInputEvent(up,true)) }
        finally { down.recycle(); up.recycle() }
    }
    private fun nodes(): List<AccessibilityNodeInfo> {
        val all=mutableListOf<AccessibilityNodeInfo>()
        fun visit(n: AccessibilityNodeInfo?) { if(n==null)return; all.add(n); for(i in 0 until n.childCount) visit(n.getChild(i)) }
        visit(inst.uiAutomation.rootInActiveWindow); return all
    }
    private fun clickNode(reason:String, predicate:(AccessibilityNodeInfo)->Boolean) {
        var node: AccessibilityNodeInfo?=null
        waitFor(reason) { node=nodes().firstOrNull(predicate); node!=null }
        var cursor=node
        while(cursor!=null) {
            if(cursor.isClickable && cursor.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return
            cursor=cursor.parent
        }
        throw AssertionError("Cannot click $reason")
    }
    private fun confirm(yes:Boolean) {
        clickNode("native consent") { it.viewIdResourceName == "android:id/button${if(yes)1 else 2}" }
    }
    private fun chooser() = waitFor("real system chooser") {
        nodes().any { it.text?.toString()=="Website share test receiver" ||
            (it.packageName?.toString()?.contains("intentresolver")==true) || it.viewIdResourceName=="android:id/chooser_header" }
    }
    private fun result(value:String) = waitFor("Promise $value") { js("window.shareResult")==JSONObject.quote(value) }
    private fun historySnapshot(): JSONObject {
        val snapshot=JSONObject().put("activityState",scenario?.state?.name)
        inst.runOnMainSync {
            val history=view.copyBackForwardList()
            snapshot.put("url",view.url).put("canGoBack",view.canGoBack()).put("historyIndex",history.currentIndex)
                .put("history",JSONArray().apply { repeat(history.size) { i ->
                    val item=history.getItemAtIndex(i)
                    put(JSONObject().put("url",item.url).put("originalUrl",item.originalUrl))
                } })
                .put("hostWindowFocus",host.hasWindowFocus()).put("webWindowFocus",view.hasWindowFocus())
                .put("finishing",host.isFinishing).put("destroyed",host.isDestroyed)
                .put("attached",view.isAttachedToWindow).put("shown",view.isShown)
                .put("imeVisible",view.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) ?: false)
        }
        val tree=nodes()
        snapshot.put("activeRootPackage",tree.firstOrNull()?.packageName?.toString())
            .put("nodeCount",tree.size).put("consentVisible",tree.any { it.viewIdResourceName=="android:id/button1" })
        return snapshot
    }
    private fun reportHistory(stage: String, snapshot: JSONObject = historySnapshot()) {
        // A diagnostic status has no class/test fields; it cannot replace a JUnit method result.
        inst.sendStatus(2,Bundle().apply { putString("webShareHistory",snapshot.put("stage",stage).toString()) })
    }
    private fun awaitHistory(reason: String, condition: (JSONObject)->Boolean) {
        var last=JSONObject()
        try { waitFor(reason,10_000) { last=historySnapshot(); condition(last) } }
        catch (failure: AssertionError) {
            reportHistory("timeout: $reason",last)
            throw AssertionError("$reason; last observed native state=$last",failure)
        }
        reportHistory(reason,last)
    }
    private fun files(both:Boolean=true) {
        val csv64=Base64.getEncoder().encodeToString(csv); val png64=Base64.getEncoder().encodeToString(png)
        js("""window.shareInput={title:'Synthetic files',files:[
            new File([Uint8Array.from(atob('$csv64'),c=>c.charCodeAt(0))],'數據.csv',{type:'text/csv'})
            ${if(both) ",new File([Uint8Array.from(atob('$png64'),c=>c.charCodeAt(0))],'pixel.png',{type:'image/png'})" else ""}]};""")
    }
    private fun selectReceiver(): Intent {
        chooser()
        // MIUI groups the two SEND targets in the test APK under its application label.
        // Only expand our own disposable test package, never a real destination.
        val testLabel=inst.context.applicationInfo.loadLabel(inst.context.packageManager).toString()
        var groupOpened=false
        waitFor("test receiver or its own application group") {
            val tree=nodes()
            if (tree.any { it.isVisibleToUser && it.text?.toString()=="Website share test receiver" }) true
            else {
                if (!groupOpened && tree.any { it.isVisibleToUser && it.text?.toString()==testLabel }) {
                    clickNode("test application group") { it.isVisibleToUser && it.text?.toString()==testLabel }
                    groupOpened=true
                }
                false
            }
        }
        clickNode("cross UID test receiver") { it.text?.toString()=="Website share test receiver" }
        val receipt=receipts.poll(20,TimeUnit.SECONDS) ?: throw AssertionError("No cross UID receipt")
        assertNull(receipt.getStringExtra("error"))
        assertEquals(inst.context.applicationInfo.uid,receipt.getIntExtra("receiverUid",-1))
        assertNotEquals(ctx.applicationInfo.uid,receipt.getIntExtra("receiverUid",-1))
        assertEquals(inst.context.packageName,receipt.getStringExtra("receiverPackage"))
        repeat(receipt.getIntExtra("count",0)) { i -> leases.add(Uri.parse(receipt.getStringExtra("uri$i")).pathSegments[0]) }
        return receipt
    }
    /** Native host precondition only: no Android permission or WebView media request is granted.
     * Mutate the actual host-owned controller's set, not the bridge or canOpenChooser callback.
     */
    @Suppress("UNCHECKED_CAST")
    private fun injectNativeMediaPrecondition() {
        inst.runOnMainSync {
            val controller=mediaController()
            val grants=controller.javaClass.getDeclaredField("grantedViews").apply { isAccessible=true }
                .get(controller) as MutableSet<WebView>
            assertTrue("fresh synthetic grant precondition",grants.add(view))
            injectedMediaGrants.add(grants to view)
            val granted=controller.javaClass.getDeclaredMethod("hasGrantedMedia",WebView::class.java).apply { isAccessible=true }
            assertEquals("actual host media predicate sees precondition",true,granted.invoke(controller,view))
        }
    }
    private fun mediaController(): Any {
        val delegate=host.javaClass.getDeclaredField("mediaPermissions\$delegate").apply { isAccessible=true }.get(host) as Lazy<*>
        return requireNotNull(delegate.value)
    }
    private fun hostShareBridge(): BotWebShareBridge {
        val bridges=host.javaClass.getDeclaredField("shareBridges").apply { isAccessible=true }.get(host) as Map<*,*>
        return bridges[view] as BotWebShareBridge
    }
    /** Counts native callbacks only; never requests audio hardware or Android runtime permission. */
    private class SyntheticAudioRequest(private val source: Uri) : PermissionRequest() {
        val grants=AtomicInteger(); val denies=AtomicInteger()
        override fun getOrigin(): Uri = source
        override fun getResources(): Array<String> = arrayOf(PermissionRequest.RESOURCE_AUDIO_CAPTURE)
        override fun grant(resources: Array<out String>) { grants.incrementAndGet() }
        override fun deny() { denies.incrementAndGet() }
    }
    private fun clearNativeMediaPrecondition() {
        inst.runOnMainSync {
            injectedMediaGrants.forEach { (grants,web) -> grants.remove(web) }; injectedMediaGrants.clear()
        }
    }
    private fun whileShareWorkerHeld(block: () -> Unit) {
        val entered=CountDownLatch(1); val release=CountDownLatch(1); val timedOut=AtomicBoolean(false)
        BotWebShareFiles.worker.execute {
            entered.countDown()
            if (!release.await(90,TimeUnit.SECONDS)) timedOut.set(true)
        }
        try {
            assertTrue("bounded share worker hold",entered.await(10,TimeUnit.SECONDS))
            block()
            assertFalse("worker did not release itself before assertions",timedOut.get())
        } finally { release.countDown() }
    }
    private fun assertDraftAndNoHandoff() {
        assertEquals("unsaved draft retained","\"UNSAVED synthetic draft\"",js("window.unsavedDraft"))
        assertEquals("no chooser authorization sent","0",js("window.choosingCount"))
        assertNull("no unsolicited receiver",receipts.poll())
        inst.runOnMainSync {
            assertSame("host retains original WebView",view,find(host.window.decorView))
            assertTrue(view.isAttachedToWindow)
            assertFalse(host.isFinishing || host.isDestroyed)
            assertTrue("no chooser intermediary",BotWebShareChooser.entries.isEmpty())
        }
    }
    private fun dismissShareSaveWarning() {
        val titleId=ctx.resources.getIdentifier("bot_web_share_after_permission_title","string",ctx.packageName)
        assertNotEquals("host share save/reload warning resource",0,titleId)
        val title=host.getString(titleId)
        waitFor("actual host save/reload warning") { nodes().any { it.text?.toString()==title } }
        clickNode("keep unsaved draft, do not reload") { it.viewIdResourceName=="android:id/button2" }
        clearNativeMediaPrecondition()
        ready()
    }

    @Test fun priorMediaGrantRejectsBeforeAllocationAndKeepsDraftNativePrecondition() {
        js("window.unsavedDraft='UNSAVED synthetic draft'"); files(false)
        injectNativeMediaPrecondition()
        whileShareWorkerHeld {
            tapShare(); result("NotAllowedError") // must settle without waiting for begin/store allocation
            assertEquals(0L,BotWebShareFiles.store(ctx).reservedBytes())
            assertEquals(0,BotWebShareFiles.store(ctx).count())
            assertDraftAndNoHandoff()
        }
        dismissShareSaveWarning()
        tapShare(); confirm(false); result("AbortError")
        waitFor("fresh request cleanup") { BotWebShareFiles.store(ctx).reservedBytes()==0L }
    }

    @Test fun mediaGrantDuringConsentAndPublishQueueRejectsNativePrecondition() {
        js("window.unsavedDraft='UNSAVED synthetic draft'"); files(false); tapShare()
        waitFor("native CSV consent before injected media precondition") { nodes().any { it.viewIdResourceName=="android:id/button1" } }
        whileShareWorkerHeld {
            injectNativeMediaPrecondition()
            confirm(true); result("NotAllowedError") // approve guard must settle BEFORE blocked publication
            assertDraftAndNoHandoff()
        }
        waitFor("approval denial cleans staged quota") { BotWebShareFiles.store(ctx).reservedBytes()==0L }
        dismissShareSaveWarning()

        tapShare()
        waitFor("second native CSV consent") { nodes().any { it.viewIdResourceName=="android:id/button1" } }
        assertEquals(csv.size.toLong(),BotWebShareFiles.store(ctx).reservedBytes())
        whileShareWorkerHeld {
            confirm(true) // begin and approve guards see no grant; publish remains queued
            awaitHistory("approval queued before injected media grant") { s ->
                s.getBoolean("hostWindowFocus") && s.getBoolean("webWindowFocus") &&
                    s.optString("activeRootPackage")==ctx.packageName && s.getInt("nodeCount")>0 && !s.getBoolean("consentVisible")
            }
            assertEquals("\"pending\"",js("window.shareResult"))
            injectNativeMediaPrecondition()
        }
        result("NotAllowedError") // post-publication guard must prevent chooser-induced destruction
        waitFor("published but undelivered quota retired") {
            BotWebShareFiles.store(ctx).reservedBytes()==0L && BotWebShareFiles.store(ctx).count()==0
        }
        assertDraftAndNoHandoff()
        dismissShareSaveWarning()
        tapShare(); confirm(true)
        assertArrayEquals("fresh sharing after denied handoff",csv,selectReceiver().getByteArrayExtra("bytes0"))
        result("resolved")
    }

    @Test fun chooserHandoffRejectsSyntheticMediaRequestBeforeHostPause() {
        val request=SyntheticAudioRequest(Uri.parse(origin))
        val grants=request.grants; val denies=request.denies; val observed=CountDownLatch(1)
        val invoked=AtomicBoolean(false); var callbackFailure: Throwable?=null
        val app=ctx.applicationContext as Application
        val lifecycle=object : Application.ActivityLifecycleCallbacks {
            override fun onActivityPrePaused(activity: Activity) {
                if (activity !== host || !invoked.compareAndSet(false,true)) return
                try {
                    // Application pre-pause precedes Activity's lifecycle callbacks. Assert this
                    // explicitly: an already-paused host would deny even without the handoff gate.
                    val ownerLifecycle=host.javaClass.getMethod("getLifecycle").invoke(host) as androidx.lifecycle.Lifecycle
                    assertEquals("permission injected before lifecycle pause",androidx.lifecycle.Lifecycle.State.RESUMED,ownerLifecycle.currentState)
                    assertTrue(hostShareBridge().hasHandoff)
                    requireNotNull(view.webChromeClient).onPermissionRequest(request)
                    assertEquals("handoff denies synchronously exactly once",1,denies.get())
                    assertEquals("never grants even synthetic audio",0,grants.get())
                    val controller=mediaController()
                    for (name in listOf("pending","prompt")) {
                        assertNull("handoff created no media $name",controller.javaClass.getDeclaredField(name).apply { isAccessible=true }.get(controller))
                    }
                    inst.sendStatus(2,Bundle().apply {
                        putString("webSharePermission","synthetic AUDIO_CAPTURE denied once with hasHandoff=true and host RESUMED; no hardware grant")
                    })
                } catch (failure: Throwable) { callbackFailure=failure }
                finally { observed.countDown() }
            }
            override fun onActivityCreated(activity: Activity, state: Bundle?) = Unit
            override fun onActivityStarted(activity: Activity) = Unit
            override fun onActivityResumed(activity: Activity) = Unit
            override fun onActivityPaused(activity: Activity) = Unit
            override fun onActivityStopped(activity: Activity) = Unit
            override fun onActivitySaveInstanceState(activity: Activity, state: Bundle) = Unit
            override fun onActivityDestroyed(activity: Activity) = Unit
        }
        app.registerActivityLifecycleCallbacks(lifecycle)
        try {
            tapShare(); confirm(true); chooser()
            assertTrue("actual chooser triggered pre-pause probe",observed.await(10,TimeUnit.SECONDS))
            callbackFailure?.let { throw AssertionError("handoff permission probe failed",it) }
            assertTrue(inst.uiAutomation.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK))
            result("AbortError"); ready()
            assertEquals("no late duplicate deny",1,denies.get()); assertEquals(0,grants.get())
            inst.runOnMainSync { assertFalse("chooser cancellation releases handoff",hostShareBridge().hasHandoff) }
        } finally { app.unregisterActivityLifecycleCallbacks(lifecycle) }
    }

    @Test fun pendingSyntheticMediaConsentWhilePublishQueuedRejectsHandoff() {
        js("window.unsavedDraft='UNSAVED synthetic draft'"); files(false); tapShare()
        waitFor("native share consent before pending permission race") { nodes().any { it.viewIdResourceName=="android:id/button1" } }
        val request=SyntheticAudioRequest(Uri.parse(origin))
        try {
            whileShareWorkerHeld {
                confirm(true)
                awaitHistory("publication queued before synthetic permission consent") { s ->
                    s.getBoolean("hostWindowFocus") && s.getBoolean("webWindowFocus") &&
                        s.optString("activeRootPackage")==ctx.packageName && s.getInt("nodeCount")>0 && !s.getBoolean("consentVisible")
                }
                inst.runOnMainSync {
                    assertFalse(hostShareBridge().hasHandoff)
                    // Actual product callback creates its native consent; never click Allow.
                    requireNotNull(view.webChromeClient).onPermissionRequest(request)
                    val controller=mediaController()
                    assertNotNull("real controller has a pending native permission",controller.javaClass.getDeclaredField("pending").apply { isAccessible=true }.get(controller))
                    val prompt=controller.javaClass.getDeclaredField("prompt").apply { isAccessible=true }.get(controller) as android.app.AlertDialog
                    assertTrue("real native media consent showing",prompt.isShowing)
                    assertEquals(0,request.denies.get()); assertEquals(0,request.grants.get())
                }
            }
            result("NotAllowedError")
            waitFor("pending permission blocks handoff and releases quota") {
                BotWebShareFiles.store(ctx).reservedBytes()==0L && BotWebShareFiles.store(ctx).count()==0
            }
            assertDraftAndNoHandoff()
            assertEquals("no media grant",0,request.grants.get())
        } finally {
            // End this synthetic renderer request through the actual product cancellation callback.
            inst.runOnMainSync { view.webChromeClient?.onPermissionRequestCanceled(request) }
        }
        // Renderer cancellation removes pending state without delivering a second native response.
        assertEquals("no unsolicited response to a renderer-cancelled request",0,request.denies.get())
        assertEquals(0,request.grants.get())
        inst.runOnMainSync {
            val controller=mediaController()
            for (name in listOf("pending","prompt")) {
                assertNull("renderer cancellation clears $name",controller.javaClass.getDeclaredField(name).apply { isAccessible=true }.get(controller))
            }
            assertFalse(hostShareBridge().hasHandoff)
        }
    }

    @Test fun nativeAndSystemCancellationSettleAndBackgroundResumeCanShareAgain() {
        tapShare(); confirm(false); result("AbortError")
        tapShare(); confirm(true); chooser()
        assertEquals("\"pending\"",js("window.shareResult"))
        assertTrue(inst.uiAutomation.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK))
        result("AbortError"); ready()
        assertTrue(inst.uiAutomation.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME))
        waitFor("host paused") { scenario!!.state==androidx.lifecycle.Lifecycle.State.CREATED || scenario!!.state==androidx.lifecycle.Lifecycle.State.STARTED }
        ctx.startActivity(BotServiceActivity.intent(ctx,service!!.id).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
        ready(); tapShare(); confirm(true)
        val received=selectReceiver()
        assertEquals(0,received.getIntExtra("count",-1))
        assertEquals("Synthetic text\nhttps://example.invalid/shared",received.getStringExtra("text"))
        result("resolved")
    }

    @Test fun multiChunkCsvAndPngReachCrossUidReceiverWithReadOnlyBytesAfterChooserPause() {
        files(); tapShare(); confirm(true)
        val receipt=selectReceiver()
        assertEquals(Intent.ACTION_SEND_MULTIPLE,receipt.getStringExtra("action"))
        assertEquals(2,receipt.getIntExtra("count",-1))
        assertArrayEquals(csv,receipt.getByteArrayExtra("bytes0")); assertArrayEquals(png,receipt.getByteArrayExtra("bytes1"))
        assertEquals("數據.csv",receipt.getStringExtra("name0")); assertEquals("text/csv",receipt.getStringExtra("type0"))
        assertEquals("pixel.png",receipt.getStringExtra("name1")); assertEquals("image/png",receipt.getStringExtra("type1"))
        assertTrue(receipt.getBooleanExtra("writeDenied0",false)); assertTrue(receipt.getBooleanExtra("writeDenied1",false))
        assertEquals(0,receipt.getIntExtra("flags",0) and (Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION))
        result("resolved"); ready()
        // Still live after chooser-induced pause and receiver finish; only test cleanup/expiry retires it.
        ctx.contentResolver.openInputStream(Uri.parse(receipt.getStringExtra("uri0")))!!.use { assertArrayEquals(csv,it.readBytes()) }
    }

    @Test fun iframeOpaqueOriginOversizeBadContentAndNavigationNeverLaunch() {
        js("""(()=>{const f=document.createElement('iframe');f.srcdoc='<script>__pocoWebShareNative.postMessage('+JSON.stringify(JSON.stringify({v:1,op:'begin',epoch:window.epoch,id:'frame',active:true,payload:{text:'frame'}}))+');parent.postMessage({fixture:"same-origin-sent"},"*");<\/script>';document.body.appendChild(f)})()""")
        waitFor("iframe raw request") { js("window.frameResult")=="\"same-origin-sent\"" }
        assertTrue(nodes().none { it.viewIdResourceName=="android:id/button1" })
        js("""(()=>{const f=document.createElement('iframe');f.sandbox='allow-scripts';f.srcdoc='<script>parent.postMessage({fixture:typeof __pocoWebShareNative},"*");<\/script>';document.body.appendChild(f)})()""")
        waitFor("opaque/wrong origin has no bridge") { js("window.frameResult")=="\"undefined\"" }
        js("window.shareInput={files:[new File([new Uint8Array(2097153)],'big.csv',{type:'text/csv'})]}")
        assertEquals("false",js("navigator.canShare(window.shareInput)"))
        tapShare(); result("TypeError")
        js("window.shareInput={files:[new File([new Uint8Array([255,254])],'bad.csv',{type:'text/csv'})]}")
        tapShare(); result("DataError")
        files(false); tapShare()
        waitFor("native file preview") { nodes().any { it.viewIdResourceName=="android:id/button1" } }
        val beforeLoad=js("window.epoch")
        inst.runOnMainSync { view.loadUrl("$origin/next") } // product onPageStarted must retire pending
        // loadUrl returns before navigation starts; the previous document can still report ready.
        // Require the destination document and a fresh native binding before checking cancellation.
        waitFor("destination document committed and rebound") {
            js("location.pathname")=="\"/next\"" && js("!!window.epoch")=="true" && js("window.epoch")!=beforeLoad
        }
        ready()
        waitFor("navigation dismissed native consent") { nodes().none { it.viewIdResourceName=="android:id/button1" } }
        waitFor("unpublished quota cleared") { BotWebShareFiles.store(ctx).reservedBytes()==0L }
        inst.runOnMainSync { assertTrue("navigation must not open a chooser",BotWebShareChooser.entries.isEmpty()) }
        js("window.shareInput={text:'after navigation'}"); tapShare(); confirm(false); result("AbortError")
    }

    @Test fun nativeChooserCopyActionResolvesOnApi35And36() {
        tapShare(); confirm(true); chooser()
        clickNode("system Copy action") {
            // Retain the original English content-description locator (some system
            // choosers include the copied preview), alongside exact Chinese labels.
            it.isVisibleToUser && (it.text?.toString()?.equals("Copy",true)==true ||
                it.contentDescription?.toString()?.contains("Copy",true)==true ||
                listOf(it.text?.toString(),it.contentDescription?.toString()).any { label -> label in setOf("複製","复制") })
        }
        result("resolved")
    }

    @Test fun sameDocumentBackRetiresApprovedPublishAndAllowsFreshShare() {
        val oldEpoch=js("window.epoch")
        // Build the SPA history through a real page click, not unactivated script-only entries
        // that Chromium may skip for native Back. This is fixture setup, never share authorization.
        js("document.querySelector('#route').style.display='block'")
        tapButton("route")
        assertEquals("trusted route click","true",js("!!window.routeClick && routeClick.trusted && routeClick.active"))
        waitFor("SPA history rebind without document commit") {
            js("location.pathname")=="\"/route-b\"" && js("window.epoch")!=oldEpoch &&
                js("navigator.canShare({text:'ready'})")=="true"
        }
        awaitHistory("native history contains traversable A then B") { s ->
            val history=s.getJSONArray("history"); val index=s.getInt("historyIndex")
            s.getBoolean("canGoBack") && index>0 &&
                history.getJSONObject(index-1).getString("url")=="$origin/route-a" &&
                history.getJSONObject(index).getString("url")=="$origin/route-b"
        }
        files(false); tapShare()
        waitFor("native CSV preview") { nodes().any { it.viewIdResourceName=="android:id/button1" } }
        assertEquals(csv.size.toLong(),BotWebShareFiles.store(ctx).reservedBytes())

        val entered=CountDownLatch(1); val release=CountDownLatch(1)
        val timedOut=AtomicBoolean(false)
        BotWebShareFiles.worker.execute {
            entered.countDown()
            if (!release.await(90,TimeUnit.SECONDS)) timedOut.set(true)
        }
        try {
            assertTrue("worker held before native approval",entered.await(10,TimeUnit.SECONDS))
            confirm(true) // actual native approval queues publish behind the bounded worker latch
            // An empty accessibility tree during dialog removal does not mean the host owns Back.
            // Require the actual resumed activity window to regain focus before the single OS Back.
            awaitHistory("host regains Back focus while publication stays queued") { s ->
                s.optString("activityState")=="RESUMED" && s.getBoolean("hostWindowFocus") &&
                    s.getBoolean("webWindowFocus") && s.getBoolean("attached") && s.getBoolean("shown") &&
                    !s.getBoolean("finishing") && !s.getBoolean("destroyed") && !s.getBoolean("imeVisible") &&
                    s.optString("activeRootPackage")==ctx.packageName && s.getInt("nodeCount")>0 &&
                    !s.getBoolean("consentVisible") && s.getBoolean("canGoBack") && s.optString("url")=="$origin/route-b"
            }
            assertEquals("\"pending\"",js("window.shareResult"))
            assertTrue(inst.uiAutomation.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK))
            awaitHistory("native Back traversed B to A") { s ->
                !s.getBoolean("finishing") && !s.getBoolean("destroyed") && s.optString("url")=="$origin/route-a" &&
                    js("location.pathname")=="\"/route-a\""
            }
            result("AbortError")
            assertEquals("no chooser handoff while worker blocked","0",js("window.choosingCount"))
            assertFalse("worker must remain blocked until cancellation",timedOut.get())
        } finally { release.countDown() } // also release on any assertion failure, before @After drains it

        waitFor("late publication retired and quota cleared") { BotWebShareFiles.store(ctx).reservedBytes()==0L }
        inst.runOnMainSync { assertTrue("no stale chooser launched",BotWebShareChooser.entries.isEmpty()) }
        assertEquals("no late chooser handoff","0",js("window.choosingCount"))
        assertNull("no unsolicited receiver",receipts.poll())
        ready()
        js("window.shareInput={text:'Fresh share after SPA Back'}")
        tapShare(); confirm(true)
        assertEquals("Fresh share after SPA Back",selectReceiver().getStringExtra("text"))
        result("resolved")
    }
}
