package android.os

import java.util.concurrent.ConcurrentLinkedQueue

class Looper { companion object { fun getMainLooper() = Looper() } }
class Handler(looper: Looper) {
    fun post(block: () -> Unit): Boolean { tasks.add(block); return true }
    companion object {
        private val tasks = ConcurrentLinkedQueue<() -> Unit>()
        fun drain() { while (true) (tasks.poll() ?: return).invoke() }
    }
}
