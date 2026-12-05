package com.wangzan101.mika.woowbot

import android.app.Activity
import android.app.AlertDialog
import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.ScriptHandler
import androidx.webkit.WebMessageCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import com.wangzan101.mika.R
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.util.Base64
import java.util.UUID

/** Per-WebView adapter. Install AFTER setProfile and BEFORE loadUrl/restoreState. Main-thread API.
 * Native source/main-frame + current selection + explicit native confirmation authorize handoff.
 * Challenge/proxy binding routes replies and retires stale requests; it is not OS document attestation.
 */
class BotWebShareBridge private constructor(
    private val activity: Activity, private val view: WebView,
    val serviceId: String, val profileName: String, private val origin: String,
    private val isSelected: () -> Boolean,
    private val canOpenChooser: () -> Boolean,
) : AutoCloseable {
    private val policy = BotOrigin.parse(origin)
    private val handler = Handler(Looper.getMainLooper())
    private val session = BotWebShareSession(view, origin)
    private var script: ScriptHandler? = null
    private var committed: String? = null
    private var paused = false
    private var closed = false
    private var pending: Pending? = null
    private var handoff: Pending? = null
    /** Main-thread read: the chooser owns the request/result, including across host pause. */
    val hasHandoff: Boolean get() = handoff != null
    private val workGate = BotWebShareWorkGate()
    private var bindingProxy: JavaScriptReplyProxy? = null
    private var epoch: String? = null
    private class Pending(val id: String, val epoch: String, val generation: Long, val proxy: JavaScriptReplyProxy,
                          val payload: BotWebSharePolicy.Payload, val started: Long) {
        var lease: String? = null
        var busy = false
        var sealed = false
        var sequence = 0
        var dialog: AlertDialog? = null
        var timer: Runnable? = null
        var settled = false
    }

    fun beforeNavigation() {
        main(); committed = null; retireHandoff(); invalidate()
    }
    /** Before native goBack/goForward and from doUpdateVisitedHistory, including SPA history.
     * Retire the old route's approval even when WebView produces no new document commit.
     * Early load callbacks cannot establish a commitment or authorize a new origin.
     */
    fun historyNavigation() {
        main()
        if (closed || committed == null) return
        retireHandoff()
        rebind() // preserves committed; invalidates pending generation before queuing the handshake
    }
    fun bind(url: String?) {
        main()
        if (closed) return
        committed = url?.takeIf { policy.allows(it) && policy.allows(view.url.orEmpty()) }
        rebind()
    }
    fun pause() {
        main(); paused = true
        // Chooser-owned capability and result survive host pause; ordinary pending work does not.
        if (handoff != null) {
            pending?.let { fail(it, "AbortError") }
            epoch?.let { post(bindingProxy, BotWebShareWire.reply("suspend", it)) }
            session.invalidate()
        } else invalidate()
    }
    fun resume() { main(); if (!closed) { paused = false; if (handoff == null) rebind() } }
    override fun close() {
        main()
        if (closed) return
        closed = true; committed = null; retireHandoff(); invalidate()
        runCatching { script?.remove() }; script = null
        runCatching { WebViewCompat.removeWebMessageListener(view, OBJECT) }
    }
    private fun active(): Boolean = !closed && !paused && committed != null && !activity.isFinishing && !activity.isDestroyed &&
        policy.allows(view.url.orEmpty()) && runCatching(isSelected).getOrDefault(false)
    private fun current(p: Pending): Boolean = pending === p && active() && p.generation == session.generation &&
        SystemClock.elapsedRealtime() - p.started in 0 until BotWebSharePolicy.REQUEST_MS
    private fun invalidate() {
        pending?.let { fail(it, "AbortError") }
        val oldEpoch = epoch
        if (oldEpoch != null) post(bindingProxy, BotWebShareWire.reply("retire", oldEpoch))
        bindingProxy = null; epoch = null; session.invalidate()
    }
    private fun rebind() {
        invalidate()
        if (!active()) return
        val challenge = UUID.randomUUID().toString()
        epoch = challenge; session.challenge(challenge)
        // Executed in current top-level document. The page can observe/forge this: NOT a trust token.
        view.evaluateJavascript("window.$BIND && window.$BIND(${JsonPrimitive(challenge)})", null)
    }
    private fun receive(actual: WebView, message: WebMessageCompat, source: Uri, mainFrame: Boolean, proxy: JavaScriptReplyProxy) {
        main()
        if (!active() || actual !== view || !mainFrame ||
            runCatching { BotOrigin.parse(source.toString()).value }.getOrNull() != origin) return
        val raw = runCatching { message.data }.getOrNull() ?: return
        val o = BotWebShareWire.objectFrom(raw) ?: return
        if (BotWebShareWire.int(o, "v") != 1) return
        val token = BotWebShareWire.str(o, "epoch") ?: return
        val op = BotWebShareWire.str(o, "op") ?: return
        if (op == "bind") {
            if (o.keys != setOf("v", "op", "epoch") || !session.bind(actual, source.toString(), mainFrame, proxy, token)) return
            bindingProxy = proxy
            post(proxy, BotWebShareWire.reply("bound", token))
            return
        }
        if (!session.accepts(actual, source.toString(), mainFrame, proxy, token)) return
        val id = BotWebShareWire.str(o, "id")?.takeIf { BotWebShareWire.idPattern.matches(it) } ?: return
        if (op == "begin") {
            if (workGate.busy() || handoff != null) {
                post(proxy, BotWebShareWire.reply("result", token, id, error = "InvalidStateError")); return
            }
            pending?.let {
                if (it.id == id) fail(it, "InvalidStateError")
                else post(proxy, BotWebShareWire.reply("result", token, id, error = "InvalidStateError"))
                return
            }
            val payload = (o["payload"] as? JsonObject)?.let(BotWebShareWire::payload)
            if (o.keys != setOf("v", "op", "epoch", "id", "payload", "active") || payload == null) {
                post(proxy, BotWebShareWire.reply("result", token, id, error = "TypeError")); return
            }
            // Advisory JS activation only. A forged true never bypasses the native consent dialog.
            if (BotWebShareWire.bool(o, "active") != true) {
                post(proxy, BotWebShareWire.reply("result", token, id, error = "NotAllowedError")); return
            }
            val p = Pending(id, token, session.generation, proxy, payload, SystemClock.elapsedRealtime())
            pending = p
            if (!chooserAllowed(p)) return // host warning/denial BEFORE any file worker allocation
            p.timer = Runnable { fail(p, "AbortError") }.also { handler.postDelayed(it, BotWebSharePolicy.REQUEST_MS) }
            work(p, { store -> store.begin(payload) }) { lease -> p.lease = lease; ack(p, 0) }
            return
        }
        val p = pending?.takeIf { it.id == id && it.proxy === proxy } ?: return
        if (op == "cancel" && o.keys == setOf("v", "op", "epoch", "id")) { fail(p, "AbortError"); return }
        if (!current(p)) { fail(p, "AbortError"); return }
        if (p.busy || p.sealed) { fail(p, "InvalidStateError"); return }
        when (op) {
            "chunk" -> {
                val seq = BotWebShareWire.int(o, "seq")
                val index = BotWebShareWire.int(o, "index")
                val offset = BotWebShareWire.int(o, "offset")
                val encoded = BotWebShareWire.str(o, "data")
                val bytes = encoded?.takeIf { it.length <= 43692 }?.let { runCatching { Base64.getDecoder().decode(it) }.getOrNull() }
                if (o.keys != setOf("v", "op", "epoch", "id", "seq", "index", "offset", "data") ||
                    seq != p.sequence + 1 || index == null || offset == null || bytes == null || bytes.size !in 1..BotWebSharePolicy.CHUNK_BYTES) {
                    fail(p, "DataError"); return
                }
                work(p, { store -> try { store.append(requireNotNull(p.lease), index, offset, bytes); "" } finally { bytes.fill(0) } }) {
                    p.sequence = seq; ack(p, seq)
                }
            }
            "finish" -> {
                if (o.keys != setOf("v", "op", "epoch", "id")) { fail(p, "DataError"); return }
                work(p, { store -> store.seal(requireNotNull(p.lease)); "" }) { p.sealed = true; confirm(p) }
            }
            else -> fail(p, "DataError")
        }
    }
    /** Only one bounded operation per view may enter the worker; cancellation also retires late results. */
    private fun work(p: Pending, action: (BotWebShareStore) -> String, done: (String) -> Unit) {
        if (!workGate.enter()) { fail(p, "InvalidStateError"); return }
        p.busy = true
        BotWebShareFiles.worker.execute {
            val result = runCatching { action(BotWebShareFiles.store(activity.applicationContext)) }
            handler.post {
                if (!current(p)) {
                    if (pending === p) fail(p, "AbortError")
                    // Gate remains held through late begin/publish cleanup, even though pending is null.
                    val lease = p.lease ?: result.getOrNull()?.takeIf { it.isNotEmpty() }
                    cleanupWithGateHeld(lease) { p.busy = false }
                } else {
                    p.busy = false; workGate.release()
                    result.fold({ done(it) }, { fail(p, "DataError") })
                }
            }
        }
    }
    private fun confirm(p: Pending) {
        if (!current(p)) { fail(p, "AbortError"); return }
        val preview = buildString {
            p.payload.title?.takeIf { it.isNotEmpty() }?.let { append(it).append("\n\n") }
            append(p.payload.sendText())
            p.payload.files.forEach { append("\n\n").append(it.name).append(" · ").append(it.type).append(" · ").append(it.size).append(" B") }
        }
        try {
            val dialog = AlertDialog.Builder(activity)
                .setTitle(activity.getString(R.string.bot_web_share_title, origin))
                .setMessage(preview)
                .setPositiveButton(R.string.bot_web_share_confirm) { _, _ -> approve(p) }
                .setNegativeButton(R.string.bot_web_share_cancel) { _, _ -> fail(p, "AbortError") }
                .setOnCancelListener { fail(p, "AbortError") }.create()
            p.dialog = dialog
            dialog.show()
            dialog.window?.decorView?.filterTouchesWhenObscured = true
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).apply {
                filterTouchesWhenObscured = true
                setOnTouchListener { _, event -> event.flags and (MotionEvent.FLAG_WINDOW_IS_OBSCURED or MotionEvent.FLAG_WINDOW_IS_PARTIALLY_OBSCURED) != 0 }
            }
        } catch (_: Exception) { fail(p, "NotAllowedError") }
    }
    private fun approve(p: Pending) {
        if (!current(p) || p.busy) { fail(p, "AbortError"); return }
        p.dialog?.dismiss(); p.dialog = null
        if (!chooserAllowed(p)) return // grants may have changed while native consent was visible
        work(p, { store -> store.publish(requireNotNull(p.lease)); "" }) {
            if (!chooserAllowed(p)) return@work // recheck after publication, immediately before handoff
            val lease = requireNotNull(p.lease)
            // Consume before launch: chooser pause cannot discard the chooser-owned lease/result.
            pending = null; p.timer?.let(handler::removeCallbacks)
            handoff = p
            post(p.proxy, BotWebShareWire.reply("choosing", p.epoch, p.id))
            try {
                BotWebShareChooser.launch(activity, sendIntent(p.payload, lease)) { selected ->
                    if (handoff === p) handoff = null
                    if (!selected || p.payload.files.isEmpty()) discard(lease)
                    result(p, if (selected) null else "AbortError")
                    if (active()) rebind()
                }
            } catch (_: Exception) {
                handoff = null; discard(lease); result(p, "NotAllowedError")
            }
        }
    }
    /** UI-thread, at most three calls per admitted request. Never part of passive isSelected/canShare.
     * Only a current request may cause the host's save/reload warning; denial never opens a chooser.
     */
    private fun chooserAllowed(p: Pending): Boolean {
        if (!current(p)) { fail(p, "AbortError"); return false }
        if (!runCatching(canOpenChooser).getOrDefault(false)) { fail(p, "NotAllowedError"); return false }
        // The callback may show UI; it must not authorize a request it synchronously invalidated.
        if (!current(p)) { fail(p, "AbortError"); return false }
        return true
    }
    private fun sendIntent(payload: BotWebSharePolicy.Payload, lease: String): Intent {
        val uris = payload.files.indices.map { BotWebShareFiles.uri(activity, lease, it) }
        return Intent(if (uris.size > 1) Intent.ACTION_SEND_MULTIPLE else Intent.ACTION_SEND).apply {
            type = if (uris.isEmpty()) "text/plain" else payload.files.map { it.type }.distinct().singleOrNull() ?: "*/*"
            payload.title?.let { putExtra(Intent.EXTRA_SUBJECT, it) }
            payload.sendText().takeIf { it.isNotEmpty() }?.let { putExtra(Intent.EXTRA_TEXT, it) }
            if (uris.isNotEmpty()) {
                if (uris.size == 1) putExtra(Intent.EXTRA_STREAM, uris[0]) else putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
                clipData = ClipData.newUri(activity.contentResolver, payload.files[0].name, uris[0]).apply {
                    uris.drop(1).forEach { addItem(ClipData.Item(it)) }
                }
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        }
    }
    private fun ack(p: Pending, seq: Int) { post(p.proxy, BotWebShareWire.reply("ack", p.epoch, p.id, seq)) }
    private fun fail(p: Pending, error: String) {
        if (pending !== p) return
        pending = null
        p.timer?.let(handler::removeCallbacks)
        p.dialog?.dismiss(); p.dialog = null
        // A running task owns cleanup until its completion; do not enqueue another task per cancel.
        if (!p.busy) p.lease?.let(::discard)
        result(p, error)
    }
    private fun result(p: Pending, error: String?) {
        if (p.settled) return
        p.settled = true
        post(p.proxy, BotWebShareWire.reply("result", p.epoch, p.id, error = error))
    }
    private fun retireHandoff() {
        handoff?.let { result(it, "AbortError") }
        // Leave chooser-owned lease for selection/cancel callback or store deadline, never page cleanup.
    }
    private fun discard(lease: String) {
        check(workGate.enter())
        cleanupWithGateHeld(lease)
    }
    private fun cleanupWithGateHeld(lease: String?, done: () -> Unit = {}) {
        BotWebShareFiles.worker.execute {
            if (lease != null) runCatching { BotWebShareFiles.store(activity.applicationContext).discard(lease) }
            handler.post { done(); workGate.release() }
        }
    }
    private fun post(proxy: JavaScriptReplyProxy?, data: String) { runCatching { proxy?.postMessage(data) } }
    private fun main() { check(Looper.myLooper() == Looper.getMainLooper()) }

    companion object {
        private const val OBJECT = "__pocoWebShareNative"
        private const val BIND = "__pocoWebShareBind"
        @JvmStatic fun install(activity: Activity, view: WebView, serviceId: String, profileName: String,
                               origin: String, isSelected: () -> Boolean,
                               canOpenChooser: () -> Boolean = { true }): BotWebShareBridge? {
            check(Looper.myLooper() == Looper.getMainLooper())
            val normalized = runCatching { BotOrigin.parse(origin).value }.getOrNull() ?: return null
            if (serviceId.isBlank() || profileName.isBlank() ||
                !WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER) ||
                !WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) return null
            val bridge = BotWebShareBridge(activity, view, serviceId, profileName, normalized, isSelected, canOpenChooser)
            return try {
                val js = activity.assets.open("woowtechbot/web-share.js").bufferedReader().use { it.readText() }
                WebViewCompat.addWebMessageListener(view, OBJECT, setOf(normalized), bridge::receive)
                bridge.script = WebViewCompat.addDocumentStartJavaScript(view, js, setOf(normalized))
                BotWebShareFiles.initialize(activity)
                bridge
            } catch (_: Exception) { bridge.close(); null }
        }
    }
}
