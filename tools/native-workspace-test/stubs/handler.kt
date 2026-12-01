package android.os

import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicBoolean

class Looper { companion object { fun getMainLooper() = Looper() } }
class Handler(looper: Looper) {
    fun post(block: () -> Unit): Boolean { if (rejectNext.compareAndSet(true, false)) return false; tasks.add(block); return true }
    companion object {
        val rejectNext = AtomicBoolean(false)
        private val tasks = ConcurrentLinkedQueue<() -> Unit>()
        fun pending() = tasks.size
        fun drain() { while (true) (tasks.poll() ?: return).invoke() }
    }
}
