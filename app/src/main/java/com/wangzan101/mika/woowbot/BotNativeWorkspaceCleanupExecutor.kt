package com.wangzan101.mika.woowbot

import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.Semaphore
import java.util.concurrent.atomic.AtomicBoolean

/** Bounded, nonblocking admission for cleanup which may wait for broker I/O.
 * Reserve before acquiring resources: every live reservation owns room for one cleanup task.
 * Rejection and cleanup failure are observable; neither falls back to the caller thread.
 */
internal class BotNativeWorkspaceCleanupExecutor(workers: Int = 2, queued: Int = 32) {
    init { require(workers > 0 && queued > 0) }
    private val permits = Semaphore(workers + queued)
    // A reserved slot covers either a queued or an executing cleanup. The queue itself
    // holds all slots, so worker handoff cannot race with releasing an executor permit.
    private val tasks = ArrayBlockingQueue<Runnable>(workers + queued)
    init {
        repeat(workers) { index ->
            Thread({ while (true) try { tasks.take().run() } catch (_: InterruptedException) { } }, "workspace-transfer-cleanup-$index")
                .apply { isDaemon = true; start() }
        }
    }

    fun reserve(): Reservation? = if (permits.tryAcquire()) Reservation() else null

    inner class Reservation internal constructor() : AutoCloseable {
        private val claimed = AtomicBoolean(false)
        /** Can be invoked once; the caller never executes action, including on rejection. */
        fun submit(action: () -> Unit): CompletionStage<Void> {
            check(claimed.compareAndSet(false, true))
            val result = CompletableFuture<Void>()
            val task = Runnable {
                var failure: Throwable? = null
                try { action() } catch (error: Throwable) { failure = error }
                finally { permits.release() }
                if (failure == null) result.complete(null) else result.completeExceptionally(failure)
            }
            if (!tasks.offer(task)) {
                permits.release()
                result.completeExceptionally(IllegalStateException("reserved cleanup queue unexpectedly full"))
            }
            return result
        }
        override fun close() { if (claimed.compareAndSet(false, true)) permits.release() }
    }
}
