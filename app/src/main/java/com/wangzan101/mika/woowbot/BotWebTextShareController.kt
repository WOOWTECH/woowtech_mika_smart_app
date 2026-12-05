package com.wangzan101.mika.woowbot

import java.net.URI
import java.util.Locale

/**
 * Unwired text-only experiment. All entry points and callbacks must run on the same UI thread.
 * Source fields must come from WebView, and Host.authenticate must prove the message's document
 * generation, not infer it from callback arrival time or accept a renderer-supplied generation.
 * The current WebView host has no such verifier and must not install this controller.
 */
internal class BotWebTextShareController(private val host: Host) {
    data class Source(val view: Any, val origin: String, val mainFrame: Boolean)
    class Document(val view: Any, val service: String, val profile: String, val origin: String, val generation: Long)
    data class Payload(val text: String?, val url: String?) {
        fun sendText(): String = listOfNotNull(text?.takeIf { it.isNotEmpty() }, url).joinToString("\n")
    }
    enum class Outcome { CANCELLED, CHOOSER_OPENED, FAILED }
    interface Host {
        /** Return a document only when platform-authenticated metadata proves this message's generation. */
        fun authenticate(source: Source): Document?
        fun isCurrent(document: Document): Boolean
        fun nowMillis(): Long
        /** Callbacks must run on the same UI thread; no web/page assertion is a user confirmation. */
        fun confirm(document: Document, payload: Payload, answer: (Boolean) -> Unit): () -> Unit
        fun schedule(delayMs: Long, action: () -> Unit): () -> Unit
        /** True means only that Android accepted opening the chooser, not that content was delivered. */
        fun openChooser(payload: Payload): Boolean
    }
    private class Pending(val id: String, val document: Document, val payload: Payload,
                          val at: Long, val reply: (Outcome) -> Unit) {
        var dismiss: () -> Unit = {}
        var stopTimer: () -> Unit = {}
    }
    private var pending: Pending? = null

    /** Returns false without a reply when sender authenticity or input validation fails. */
    fun request(source: Source, id: String, payload: Payload, reply: (Outcome) -> Unit): Boolean {
        if (pending != null) return false
        val doc = authenticated(source) ?: return false
        if (!ID.matches(id) || !valid(payload)) return false
        val now = runCatching { host.nowMillis() }.getOrNull()?.takeIf { it >= 0 } ?: return false
        val item = Pending(id, doc, payload, now, reply)
        pending = item
        try {
            val stop = host.schedule(TIMEOUT_MS) { cancelItem(item, true) }
            if (pending !== item) { stop(); return true }
            item.stopTimer = stop
            val dismiss = host.confirm(doc, payload) { accepted -> answer(item, accepted) }
            if (pending === item) item.dismiss = dismiss else dismiss()
        } catch (_: Exception) {
            if (pending === item) { pending = null; runCatching { item.stopTimer() } }
            return false
        }
        return true
    }

    /** A page may cancel its own current request; cancellation never launches the chooser. */
    fun cancel(source: Source, id: String): Boolean {
        val item = pending ?: return false
        val doc = authenticated(source) ?: return false
        if (item.id != id || !same(item.document, doc)) return false
        cancelItem(item, true)
        return true
    }

    /** Host must invoke before every navigation, service switch, pause, destruction or lost proof. */
    fun invalidate() { pending?.let { cancelItem(it, false) } }

    private fun authenticated(source: Source): Document? {
        if (!source.mainFrame) return null
        val origin = runCatching { BotOrigin.parse(source.origin).value }.getOrNull() ?: return null
        val document = runCatching { host.authenticate(source) }.getOrNull() ?: return null
        if (document.view !== source.view || document.origin != origin || !current(document)) return null
        return document
    }
    private fun current(document: Document) = runCatching { host.isCurrent(document) }.getOrDefault(false)
    private fun same(a: Document, b: Document) = a.view === b.view && a.service == b.service && a.profile == b.profile &&
        a.origin == b.origin && a.generation == b.generation
    private fun answer(item: Pending, accepted: Boolean) {
        if (pending !== item) return
        val now = runCatching { host.nowMillis() }.getOrNull()
        if (now == null) { cancelItem(item, false); return }
        if (!current(item.document)) { cancelItem(item, false); return }
        if (!accepted || now < item.at || now - item.at >= TIMEOUT_MS) { cancelItem(item, true); return }
        // Ownership is consumed before launch; reentrant/double callbacks cannot launch twice.
        pending = null
        runCatching { item.stopTimer() }
        runCatching { item.dismiss() }
        // Host must validate the same owner at launch on this thread; no asynchronous dispatch here.
        val launched = current(item.document) && runCatching { host.openChooser(item.payload) }.getOrDefault(false)
        if (current(item.document)) runCatching { item.reply(if (launched) Outcome.CHOOSER_OPENED else Outcome.FAILED) }
    }
    private fun cancelItem(item: Pending, reply: Boolean) {
        if (pending !== item) return
        pending = null
        runCatching { item.stopTimer() }
        runCatching { item.dismiss() }
        if (reply && current(item.document)) runCatching { item.reply(Outcome.CANCELLED) }
    }

    companion object {
        const val TIMEOUT_MS = 30_000L
        const val MAX_TEXT_BYTES = 8192
        const val MAX_URL_BYTES = 2048
        private val ID = Regex("[A-Za-z0-9_-]{1,64}")
        private fun safeText(value: String) = value.none {
            (it.isISOControl() && it != '\n' && it != '\t') || it in '\u202A'..'\u202E' || it in '\u2066'..'\u2069' ||
                it == '\u200E' || it == '\u200F' || it == '\u061C'
        }
        fun valid(payload: Payload): Boolean {
            val text = payload.text
            if (text != null && (text.length > MAX_TEXT_BYTES || text.toByteArray(Charsets.UTF_8).size > MAX_TEXT_BYTES || !safeText(text))) return false
            val url = payload.url
            if (url != null) {
                if (url.isEmpty() || url.length > MAX_URL_BYTES || url.toByteArray(Charsets.UTF_8).size > MAX_URL_BYTES ||
                    !safeText(url) || url.any { it.isWhitespace() || it.isISOControl() || it == '\\' }) return false
                val valid = runCatching {
                    val uri = URI(url)
                    uri.scheme?.lowercase(Locale.ROOT) == "https" && !uri.host.isNullOrEmpty() && uri.rawUserInfo == null &&
                        (uri.port == -1 || uri.port in 1..65535)
                }.getOrDefault(false)
                if (!valid) return false
            }
            return !text.isNullOrEmpty() || url != null
        }
    }
}
