package com.wangzan101.mika.woowbot

/** Identity comes from the native authenticated session, never from the document or a page.
 * sessionId/clientId are opaque native identities, not credentials or bearer tokens. */
internal data class BotProfileBinding(val connectionId: String, val generation: Long,
    val sessionId: String, val clientId: String, val origin: String, val environmentId: String)

/**
 * Unimplemented integration boundary. withLock must synchronously hold the SAME exclusion
 * mechanism as connection/session/generation changes, across processes, until block returns.
 * The lock must reject same-thread reentrant mutations, including session revocation and scope
 * changes; no operation may change binding/floors during an action. ThreadLocal below guards
 * only this candidate's calls; it cannot enforce host lock discipline or direct host mutations.
 * The host must enforce this rule for all mutation paths or this candidate is unsafe to use.
 * Its clock must provide a
 * fresh, independently rollback-protected trusted time on every call, including after I/O.
 * Floors must be read and persisted
 * durably and atomically for this connection/environment, with no rollback on restart/logout.
 * Failure of locking, time, identity, or I/O must fail closed. No production implementation exists.
 */
internal interface BotProfileCounterStore {
    data class Floor(val releaseCounter: Long, val timeMillis: Long)
    interface Locked {
        /** Evaluate preloaded lock-protected state without blocking or I/O. At the supplied
         * trusted time, return null for a revoked, expired or unauthorized session (including
         * loss of client scope), even if all IDs are unchanged. A generation change is an
         * equivalent way to invalidate previously bound proofs. */
        fun currentBinding(trustedTimeMillis: Long): BotProfileBinding?
        fun trustedTimeMillis(): Long?
        fun readFloor(connectionId: String, environmentId: String): Floor
        fun persistFloor(connectionId: String, environmentId: String, floor: Floor): Boolean
    }
    fun <T : Any> withLock(block: (Locked) -> T?): T?
}

internal object BotProfileCommit {
    private const val maxSafe = 9007199254740991L
    private val active = ThreadLocal<Boolean>()
    private fun <T : Any> nonReentrant(block: () -> T?): T? {
        if (active.get() == true) return null
        active.set(true)
        return try { block() } finally { active.remove() }
    }
    internal class BoundProof internal constructor(private val binding: BotProfileBinding,
        private val proof: BotSignedProfileVerifier.Proof) {
        private fun <T : Any> useLocked(state: BotProfileCounterStore.Locked, earliest: Long,
            action: (BotSignedProfileVerifier.Proof) -> T): T? {
            val now = state.trustedTimeMillis() ?: return null
            if (now !in 0..maxSafe || now < earliest || now >= proof.expiresAtMs) return null
            if (state.currentBinding(now) != binding) return null
            val floor = state.readFloor(binding.connectionId, binding.environmentId)
            if (floor.releaseCounter !in 0..maxSafe || floor.timeMillis !in 0..maxSafe ||
                now < floor.timeMillis || proof.releaseCounter < floor.releaseCounter) return null
            if (!state.persistFloor(binding.connectionId, binding.environmentId,
                    BotProfileCounterStore.Floor(proof.releaseCounter, now))) return null
            // Logical linearization point: this checked clock sample while the identity lock is
            // held. The final binding check validates identity at that sample, not wall time at
            // action entry. A later thread suspension can carry execution past expiry.
            val authorizationTime = state.trustedTimeMillis() ?: return null
            if (authorizationTime !in now..maxSafe || authorizationTime >= proof.expiresAtMs) return null
            if (state.currentBinding(authorizationTime) != binding) return null
            return action(proof)
        }
        internal fun commit(store: BotProfileCounterStore, earliest: Long): BoundProof? =
            nonReentrant { store.withLock { state -> useLocked(state, earliest) { this } } }

        internal fun use(store: BotProfileCounterStore, action: (BotSignedProfileVerifier.Proof) -> Unit): Boolean =
            nonReentrant { store.withLock { state -> useLocked(state, 0) { action(it); true } } } == true
    }

    /** Verification may take time; fresh identity, time and floors are rechecked under the lock. */
    fun verifyAndCommit(binding: BotProfileBinding, document: ByteArray,
        inputs: BotSignedProfileVerifier.Inputs, store: BotProfileCounterStore): BoundProof? = runCatching {
        require(active.get() != true)
        require(binding.connectionId.isNotBlank() && binding.sessionId.isNotBlank() && binding.clientId.isNotBlank())
        require(binding.generation >= 0 && binding.origin == inputs.origin && binding.origin == inputs.session.origin &&
            binding.environmentId == inputs.session.environmentId)
        val proof = BotSignedProfileVerifier.verify(document, inputs) ?: return null
        val bound = BoundProof(binding, proof)
        bound.commit(store, inputs.now)
    }.getOrNull()

    /** The synchronous action runs under the lock after a checked clock sample, but may be
     * delayed past expiry by scheduling. No atomic trusted clock/effect is implemented here.
     * The host and each operation must independently enforce real execution deadlines; never
     * enqueue or defer effects. Consume only proof snapshots. These are host prerequisites. */
    fun useIfCurrent(bound: BoundProof, store: BotProfileCounterStore,
        action: (BotSignedProfileVerifier.Proof) -> Unit): Boolean = runCatching {
        bound.use(store, action)
    }.getOrDefault(false)
}
