package com.wangzan101.mika.woowbot

import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Unwired native preflight. This API can only return a block: it cannot create a session,
 * load a renderer, register a listener, answer hello, or advertise operations. The app has
 * no production profile verifier, trust root, trusted clock, or lifecycle owner yet.
 */
internal class BotNativeWorkspaceEntryCandidate private constructor(
    private val identity: BotNativeSessionIdentity,
    private val profileProbe: ProfileProbe?,
) {
    /** Native selection and monotonically changing owner generation, never renderer data. */
    data class Selection(val connection: BotNativeConnection, val generation: Long) {
        override fun toString() = "Selection([redacted])"
    }
    fun interface NativeSelection { fun current(): Selection? }

    enum class Block {
        NO_SELECTION, INVALID_SELECTION, PROFILE_UNAVAILABLE, BUSY, SCHEDULING_FAILED,
        SESSION_REJECTED, SELECTION_CHANGED, PROFILE_REJECTED, PROFILE_MISMATCH,
        UNSUPPORTED_VERSION, EXPIRED, OWNER_UNAVAILABLE,
    }

    /** Synthetic-only observation shape. These values are not a proof and confer no authority. */
    internal data class ProfileObservation(val connectionId: String, val origin: String, val environmentId: String,
        val sessionId: String, val generation: Long, val scopes: Set<String>, val manifestVersion: Int,
        val routePolicy: String, val releaseCounter: Long, val expiresAt: Long) {
        override fun toString() = "ProfileObservation([redacted])"
    }
    internal fun interface ProfileProbe {
        /** Test seam only; a real implementation must independently verify and bind an immutable profile. */
        fun inspect(selection: Selection, session: BotNativeSessionIdentity.Result.Checked): ProfileObservation?
    }

    private val pending = AtomicBoolean(false)

    /**
     * The native owner supplies prompt, nonblocking snapshots and a monotonically increasing
     * generation. Executor must enqueue off the WebView thread; the clock must be trusted in
     * any future authorization. The returned diagnosis never authorizes a later action.
     */
    fun beforeRendererHello(selected: NativeSelection, clock: () -> Long, executor: Executor): CompletionStage<Block> {
        val captured = runCatching { selected.current() }.getOrNull()
            ?: return CompletableFuture.completedFuture(Block.NO_SELECTION)
        if (captured.generation < 0 || captured.connection.retired || !captured.connection.verified ||
            !captured.connection.environmentFromPairing)
            return CompletableFuture.completedFuture(Block.INVALID_SELECTION)
        val probe = profileProbe ?: return CompletableFuture.completedFuture(Block.PROFILE_UNAVAILABLE)
        if (!pending.compareAndSet(false, true)) return CompletableFuture.completedFuture(Block.BUSY)
        val result = CompletableFuture<Block>()
        val claimed = AtomicBoolean(false)
        try {
            executor.execute {
                if (!claimed.compareAndSet(false, true)) return@execute
                val block = try { inspect(captured, selected, clock, probe) } catch (_: Exception) { Block.PROFILE_REJECTED }
                pending.set(false)
                result.complete(block)
            }
        } catch (_: Exception) {
            if (claimed.compareAndSet(false, true)) { pending.set(false); result.complete(Block.SCHEDULING_FAILED) }
        }
        return result
    }

    private fun inspect(captured: Selection, selected: NativeSelection, clock: () -> Long, probe: ProfileProbe): Block {
        fun same(): Boolean = runCatching { selected.current() == captured }.getOrDefault(false)
        if (!same()) return Block.SELECTION_CHANGED
        val checked = identity.check(captured.connection, { if (same()) captured.connection else null }, clock)
        if (!same()) return Block.SELECTION_CHANGED
        if (checked !is BotNativeSessionIdentity.Result.Checked) return Block.SESSION_REJECTED
        val observation = probe.inspect(captured, checked) ?: return Block.PROFILE_REJECTED
        if (!same()) return Block.SELECTION_CHANGED
        if (observation.connectionId != checked.connectionId || observation.origin != checked.origin ||
            observation.environmentId != checked.environmentId || observation.sessionId != checked.sessionId ||
            observation.generation != captured.generation || observation.scopes != checked.scopes)
            return Block.PROFILE_MISMATCH
        if (observation.manifestVersion !in 1..2 || observation.routePolicy != BotNativeWorkspaceRoutes.POLICY ||
            observation.releaseCounter !in 1..9007199254740991L || checked.scopes != setOf("client"))
            return Block.UNSUPPORTED_VERSION
        val now = runCatching(clock).getOrNull() ?: return Block.EXPIRED
        if (now < 0 || now >= checked.expiresAt || now >= observation.expiresAt) return Block.EXPIRED
        if (!same()) return Block.SELECTION_CHANGED
        // Even a matching synthetic observation is not a verified profile or a lifecycle lease.
        return Block.OWNER_UNAVAILABLE
    }

    companion object {
        /** The only production factory has no profile authority and cannot start a renderer. */
        fun disabled(): BotNativeWorkspaceEntryCandidate = BotNativeWorkspaceEntryCandidate(BotNativeSessionIdentity(), null)
        /** Supplies synthetic observations, never an authorization path. */
        internal fun syntheticForTest(identity: BotNativeSessionIdentity, profile: ProfileProbe) =
            BotNativeWorkspaceEntryCandidate(identity, profile)
    }
}
