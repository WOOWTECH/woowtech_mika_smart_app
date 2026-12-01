package com.wangzan101.mika.woowbot

import java.io.Closeable
import java.util.concurrent.atomic.AtomicBoolean

/** Shared by all upload and download handles in a single document generation. */
internal class BotNativeWorkspaceTransferQuota {
    private var count = 0

    @Synchronized fun acquire(): Lease {
        if (count >= 2) throw BotNativeWorkspaceHttp.Failure("BUSY")
        count++
        return Lease(this)
    }

    @Synchronized private fun release() { check(count > 0); count-- }

    class Lease internal constructor(private val owner: BotNativeWorkspaceTransferQuota) : Closeable {
        private val released = AtomicBoolean(false)
        override fun close() { if (released.compareAndSet(false, true)) owner.release() }
    }
}
