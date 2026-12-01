package com.wangzan101.mika.woowbot

/**
 * Unwired integration boundary. Production must implement this using durable atomic storage;
 * commit must hold the same exclusion mechanism as selection/generation changes, compare both
 * floors again, persist synchronously, and fail closed on any I/O or untrusted-clock failure.
 */
internal interface BotProfileCounterStore {
    data class Floor(val releaseCounter: Long, val timeMillis: Long)
    fun read(connectionId: String, environmentId: String): Floor
    fun commitIfCurrent(connectionId: String, environmentId: String, generation: Long,
        releaseCounter: Long, timeMillis: Long): Boolean
}

internal object BotProfileCommit {
    /** Native identity and trusted time are supplied by the caller, never by the page. */
    fun verifyAndCommit(connectionId: String, generation: Long, document: ByteArray,
        inputs: BotSignedProfileVerifier.Inputs, counters: BotProfileCounterStore): BotSignedProfileVerifier.Proof? =
        runCatching {
            require(connectionId.isNotBlank() && generation >= 0)
            val environment = inputs.session.environmentId
            val floor = counters.read(connectionId, environment)
            require(floor.releaseCounter >= 0 && floor.timeMillis >= 0 && inputs.now >= floor.timeMillis)
            val bound = inputs.copy(minimumReleaseCounter = maxOf(inputs.minimumReleaseCounter, floor.releaseCounter))
            val proof = BotSignedProfileVerifier.verify(document, bound) ?: return null
            if (!counters.commitIfCurrent(connectionId, environment, generation, proof.releaseCounter, inputs.now)) return null
            proof
        }.getOrNull()
}
