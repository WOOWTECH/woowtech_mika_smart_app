package com.wangzan101.mika.woowbot

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebMessageCompat
import androidx.webkit.WebViewCompat
import com.wangzan101.mika.R
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * Unregistered candidate: the actual BotServiceActivity does not have an authenticated document
 * generation verifier. Do not install this listener until such a verifier and lifecycle wiring exist.
 * All methods must run on the main thread. The verifier must use native callback/document metadata,
 * not page messages, a JS nonce, the current pageStarts counter, or a generic recent touch.
 */
internal class BotWebTextShareAndroid(
    private val activity: Activity,
    private val verifier: Verifier,
) : WebViewCompat.WebMessageListener {
    interface Verifier {
        fun authenticate(source: BotWebTextShareController.Source): BotWebTextShareController.Document?
        fun isCurrent(document: BotWebTextShareController.Document): Boolean
    }
    private val handler = Handler(Looper.getMainLooper())
    private val controller = BotWebTextShareController(object : BotWebTextShareController.Host {
        override fun authenticate(source: BotWebTextShareController.Source) = verifier.authenticate(source)
        override fun isCurrent(document: BotWebTextShareController.Document) = verifier.isCurrent(document)
        override fun nowMillis() = SystemClock.elapsedRealtime()
        override fun schedule(delayMs: Long, action: () -> Unit): () -> Unit {
            val task = Runnable(action)
            check(handler.postDelayed(task, delayMs))
            return { handler.removeCallbacks(task) }
        }
        override fun confirm(document: BotWebTextShareController.Document, payload: BotWebTextShareController.Payload,
                             answer: (Boolean) -> Unit): () -> Unit {
            val dialog = AlertDialog.Builder(activity)
                .setTitle(activity.getString(R.string.bot_web_text_share_title, document.origin))
                .setMessage(payload.sendText())
                .setPositiveButton(R.string.bot_web_text_share_confirm) { _, _ -> answer(true) }
                .setNegativeButton(R.string.bot_web_text_share_cancel) { _, _ -> answer(false) }
                .setOnCancelListener { answer(false) }
                .create()
            try {
                dialog.show()
                dialog.window?.decorView?.filterTouchesWhenObscured = true
            } catch (failure: Exception) {
                runCatching { dialog.dismiss() }
                throw failure
            }
            return { dialog.dismiss() }
        }
        override fun openChooser(payload: BotWebTextShareController.Payload): Boolean = runCatching {
            activity.startActivity(BotShareOut.chooser(activity, BotWebTextShareIntents.send(payload), null))
            true
        }.getOrDefault(false)
    })

    override fun onPostMessage(view: WebView, message: WebMessageCompat, sourceOrigin: Uri,
                               isMainFrame: Boolean, replyProxy: JavaScriptReplyProxy) {
        val source = BotWebTextShareController.Source(view, sourceOrigin.toString(), isMainFrame)
        // Reject before parsing unless a host can actually authenticate this callback's document.
        if (!isMainFrame || runCatching { verifier.authenticate(source) }.getOrNull() == null) return
        val raw = runCatching { message.data }.getOrNull() ?: return
        when (val request = BotWebTextShareWire.decode(raw)) {
            is BotWebTextShareWire.Message.Request -> controller.request(source, request.id, request.payload) { outcome ->
                val reply = JsonObject(mapOf("id" to JsonPrimitive(request.id), "outcome" to JsonPrimitive(outcome.name)))
                runCatching { replyProxy.postMessage(reply.toString()) }
            }
            is BotWebTextShareWire.Message.Cancel -> controller.cancel(source, request.id)
            null -> Unit
        }
    }
    fun invalidate() = controller.invalidate()
}

/** Candidate never grants a URI: only plain text and an HTTPS URL encoded as text. */
internal object BotWebTextShareIntents {
    fun send(payload: BotWebTextShareController.Payload): Intent {
        require(BotWebTextShareController.valid(payload))
        return Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, payload.sendText())
    }
}
