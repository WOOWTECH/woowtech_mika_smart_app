package com.wangzan101.mika.woowbot

/** Identity comes from the native authenticated session, never from the document or a page.
 * sessionId/clientId are opaque native identities, not credentials or bearer tokens. */
internal data class BotProfileBinding(val connectionId: String, val generation: Long,
    val sessionId: String, val clientId: String, val origin: String, val environmentId: String)

/**
 * Unimplemented integration boundary. withLock must synchronously hold the SAME exclusion
 * mechanism as connection/session/generation changes, across processes, until block returns.
 * Its time source must be trusted and fresh inside the lock. Floors must be read and persisted
 * durably and atomically for this connection/environment, with no rollback on restart/logout.
 * Failure of locking, time, identity, or I/O must fail closed. No production implementation exists.
 */
internal interface BotProfileCounterStore {
    data class Floor(val releaseCounter: Long, val timeMillis: Long)
    interface Locked {
        fun currentBinding(): BotProfileBinding?
        fun trustedTimeMillis(): Long?
        fun readFloor(connectionId: String, environmentId: String): Floor
        fun persistFloor(connectionId: String, environmentId: String, floor: Floor): Boolean
    }
    fun <T : Any> withLock(block: (Locked) -> T?): T?
}

internal object BotProfileCommit {
    private const val maxSafe = 9007199254740991L
    internal class BoundProof internal constructor(private val binding: BotProfileBinding,
        private val proof: BotSignedProfileVerifier.Proof) {
        private fun <T : Any> useLocked(state: BotProfileCounterStore.Locked, earliest: Long,
            action: (BotSignedProfileVerifier.Proof) -> T): T? {
            if (state.currentBinding() != binding) return null
            val now = state.trustedTimeMillis() ?: return null
            if (now !in 0..maxSafe || now < earliest || now >= proof.expiresAtMs) return null
            val floor = state.readFloor(binding.connectionId, binding.environmentId)
            if (floor.releaseCounter !in 0..maxSafe || floor.timeMillis !in 0..maxSafe ||
                now < floor.timeMillis || proof.releaseCounter < floor.releaseCounter) return null
            if (!state.persistFloor(binding.connectionId, binding.environmentId,
                    BotProfileCounterStore.Floor(proof.releaseCounter, now))) return null
            return action(proof)
        }
        internal fun commit(store: BotProfileCounterStore, earliest: Long): BoundProof? =
            store.withLock { state -> useLocked(state, earliest) { this } }

        internal fun use(store: BotProfileCounterStore, action: (BotSignedProfileVerifier.Proof) -> Unit): Boolean =
            store.withLock { state -> useLocked(state, 0) { action(it); true } } == true
    }

    /** Verification may take time; fresh identity, time and floors are rechecked under the lock. */
    fun verifyAndCommit(binding: BotProfileBinding, document: ByteArray,
        inputs: BotSignedProfileVerifier.Inputs, store: BotProfileCounterStore): BoundProof? = runCatching {
        require(binding.connectionId.isNotBlank() && binding.sessionId.isNotBlank() && binding.clientId.isNotBlank())
        require(binding.generation >= 0 && binding.origin == inputs.origin && binding.origin == inputs.session.origin &&
            binding.environmentId == inputs.session.environmentId)
        val proof = BotSignedProfileVerifier.verify(document, inputs) ?: return null
        val bound = BoundProof(binding, proof)
        bound.commit(store, inputs.now)
    }.getOrNull()

    /** The synchronous action itself runs under the same lock after a fresh recheck.
     * It must consume only this proof's snapshots and must not defer use until after returning. */
    fun useIfCurrent(bound: BoundProof, store: BotProfileCounterStore,
        action: (BotSignedProfileVerifier.Proof) -> Unit): Boolean = runCatching {
        bound.use(store, action)
    }.getOrDefault(false)
}
