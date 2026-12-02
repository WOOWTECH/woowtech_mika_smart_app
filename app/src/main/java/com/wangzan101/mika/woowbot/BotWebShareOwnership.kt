package com.wangzan101.mika.woowbot

/** Held through cancellation AND late worker cleanup, independently of the current pending request. */
internal class BotWebShareWorkGate {
    private var held = false
    fun enter(): Boolean { if (held) return false; held = true; return true }
    fun busy() = held
    fun release() { check(held); held = false }
}

/** An expired receiver cannot monopolize the logical open-reader quota by retaining descriptors. */
internal class BotWebShareReaders(private val max: Int = 16) {
    class Permit internal constructor(internal val lease: String) { internal var live = true }
    private val permits = mutableSetOf<Permit>()
    @Synchronized fun acquire(lease: String): Permit? {
        if (permits.size >= max) return null
        return Permit(lease).also { permits.add(it) }
    }
    @Synchronized fun release(permit: Permit) { permit.live = false; permits.remove(permit) }
    @Synchronized fun retire(lease: String) { permits.filter { it.lease == lease }.forEach(::release) }
    @Synchronized fun valid(permit: Permit) = permit.live
    @Synchronized fun count() = permits.size
}

/** A chooser opening is not success. Only the OS selection callback supplies success. */
internal class BotWebShareChoice(private val settled: (Boolean) -> Unit) {
    private var done = false
    fun selected() { finish(true) }
    fun cancelledOrFailed() { finish(false) }
    private fun finish(selected: Boolean) { if (!done) { done = true; settled(selected) } }
    companion object {
        /** Android 35 constants: UNKNOWN=-1 (including redacted cross-profile action),
         * SELECTED_COMPONENT=0, COPY=1, EDIT=2. Must be an actual OS callback; no callback is null/false.
         */
        fun completedCallback(resultType: Int?, legacyComponent: Boolean): Boolean =
            if (resultType != null) resultType in -1..2 else legacyComponent
    }
}
