package com.wangzan101.mika.core.woowbot.push

/** Prevent a persisted job from completing before a scheduled retirement is persisted. */
class BotPushRetirementGate {
    private val lock = Any()
    fun retire(schedule: () -> Boolean, persist: () -> Boolean, invalidate: () -> Unit): Boolean = synchronized(lock) {
        if (!schedule()) return@synchronized false
        if (!persist()) return@synchronized false
        invalidate()
        true
    }
    /** Job entry waits for an in-process retirement's schedule/persist critical section. */
    fun awaitRetirement() { synchronized(lock) { } }
}
