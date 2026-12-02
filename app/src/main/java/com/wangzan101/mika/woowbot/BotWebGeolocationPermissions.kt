package com.wangzan101.mika.woowbot

/** A single foreground, document-bound request. All methods and Host callbacks run on the main thread. */
internal class BotWebGeolocationPermissions(private val host: Host) {
    internal interface Host {
        fun nowMillis(): Long // monotonic clock
        fun schedule(delayMillis: Long, action: () -> Unit): () -> Unit
        fun showConsent(origin: String, answer: (Boolean) -> Unit): () -> Unit
        fun hasCoarseLocation(): Boolean
        fun requestCoarseLocation(requestId: Long)
    }

    private class Pending(
        val id: Long, val origin: String, val deadline: Long,
        val current: () -> Boolean, val reply: (Boolean) -> Unit,
    ) {
        var cancelTimer: (() -> Unit)? = null
        var dismiss: (() -> Unit)? = null
        var stage = Stage.CONSENT
    }
    private enum class Stage { CONSENT, SYSTEM }
    private var pending: Pending? = null
    // An Android result has no request id. Never launch a second prompt until the first result arrives.
    private var systemInFlight: Long? = null

    fun request(origin: String, selectedOrigin: String, current: () -> Boolean, reply: (Boolean) -> Unit) {
        val canonical = runCatching { BotOrigin.parse(origin) }.getOrNull()
        val selected = runCatching { BotOrigin.parse(selectedOrigin) }.getOrNull()
        if (pending != null || systemInFlight != null || canonical == null || selected == null ||
            canonical.insecureLan || selected.insecureLan || canonical.value != selected.value || !safeCurrent(current)) {
            reply(false)
            return
        }
        val now = host.nowMillis()
        val item = Pending(nextId.incrementAndGet(), canonical.value, now + TIMEOUT_MS, current, reply)
        pending = item
        try {
            val cancel = host.schedule(TIMEOUT_MS) { if (pending === item) settle(item, false) }
            if (pending === item) item.cancelTimer = cancel else cancel()
            if (pending !== item) return
            val dismiss = host.showConsent(item.origin) { allowed -> consent(item, allowed) }
            if (pending === item && item.stage == Stage.CONSENT) item.dismiss = dismiss else dismiss()
        } catch (_: Exception) {
            if (pending === item) settle(item, false)
        }
    }

    private fun consent(item: Pending, allowed: Boolean) {
        if (pending !== item || item.stage != Stage.CONSENT) return
        if (!allowed || !valid(item)) { settle(item, false); return }
        if (runCatching { host.hasCoarseLocation() }.getOrDefault(false)) { settle(item, true); return }
        item.stage = Stage.SYSTEM
        item.dismiss?.invoke(); item.dismiss = null
        systemInFlight = item.id
        try { host.requestCoarseLocation(item.id) } catch (_: Exception) {
            systemInFlight = null
            settle(item, false)
        }
    }

    /** Call once for the outstanding Activity Result, including after a cancel or timeout. */
    fun canConfirmSystemResult(requestId: Long): Boolean =
        systemInFlight == requestId && pending?.let { it.id == requestId && it.stage == Stage.SYSTEM && valid(it) } == true

    fun systemResult(requestId: Long, granted: Boolean) {
        val id = systemInFlight?.takeIf { it == requestId } ?: return
        systemInFlight = null
        val item = pending?.takeIf { it.id == id && it.stage == Stage.SYSTEM } ?: return
        settle(item, granted && runCatching { host.hasCoarseLocation() }.getOrDefault(false))
    }

    /** Navigation, selection change, hidden prompt, background, destruction or owner replacement. */
    fun cancel() { pending?.let { settle(it, false) } }

    /** The Android permission dialog can pause the activity; the site's dialog cannot. */
    fun activityPaused() { pending?.takeIf { it.stage == Stage.CONSENT }?.let { settle(it, false) } }

    private fun valid(item: Pending): Boolean = runCatching {
        host.nowMillis() < item.deadline && safeCurrent(item.current)
    }.getOrDefault(false)

    private fun settle(item: Pending, allow: Boolean) {
        if (pending !== item) return
        val result = allow && valid(item)
        pending = null
        runCatching { item.cancelTimer?.invoke() }
        runCatching { item.dismiss?.invoke() }
        item.reply(result)
    }

    private fun safeCurrent(current: () -> Boolean) = runCatching(current).getOrDefault(false)

    companion object {
        internal const val TIMEOUT_MS = 60_000L
        private val nextId = java.util.concurrent.atomic.AtomicLong()
    }
}
