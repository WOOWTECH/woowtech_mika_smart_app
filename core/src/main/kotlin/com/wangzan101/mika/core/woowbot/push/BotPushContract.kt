package com.wangzan101.mika.core.woowbot.push

/** Proposed WOOWTECH bot v1 data-only payload. No URLs, names or message content. */
object BotPushContract {
    const val DEVICE_PATH = "/api/push/device"
    // "failed" (owner 2026-11-27): a run that ended in an error, for example a used-up model quota. Older apps ignore it.
    val kinds = setOf("finished", "failed", "permission", "attention")
    private val id = Regex("[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}")
    private val fields = setOf("v", "serviceId", "botId", "threadId", "eventId", "reason")
    fun validId(value: String) = id.matches(value)
    fun parse(data: Map<String, String>): BotPushTarget? {
        if (data.keys != fields || data["v"] != "1") return null
        val ids = listOf("serviceId", "botId", "threadId", "eventId").map { data.getValue(it) }
        if (ids.any { !validId(it) } || data["reason"] !in kinds) return null
        return BotPushTarget(ids[0], ids[1], ids[2], ids[3], data.getValue("reason"))
    }
}

/** A notification may only select a bot/thread the authenticated native service actually returned. */
enum class BotNativeTapStatus { VERIFIED, RETRY, REJECT }

object BotNativeTapDecision {
    fun combine(local: BotNativeTapStatus, remote: BotNativeTapStatus): BotNativeTapStatus = when {
        local == BotNativeTapStatus.REJECT || remote == BotNativeTapStatus.REJECT -> BotNativeTapStatus.REJECT
        local == BotNativeTapStatus.VERIFIED && remote == BotNativeTapStatus.VERIFIED -> BotNativeTapStatus.VERIFIED
        else -> BotNativeTapStatus.RETRY
    }
}

object BotNativePushNavigation {
    fun identityMatches(captured: String?, verified: String?, ledger: String?): Boolean =
        captured != null && captured.matches(Regex("[0-9a-f]{64}")) && captured == verified && captured == ledger
    fun matches(serviceId: String, intentServiceId: String?, botId: String?, threadId: String?,
        responseBotId: String?, responseThreadId: String?): Boolean =
        serviceId == intentServiceId && botId != null && threadId != null &&
            BotPushContract.validId(botId) && BotPushContract.validId(threadId) &&
            botId == responseBotId && threadId == responseThreadId
}

data class BotPushTarget(val serviceId: String, val botId: String, val threadId: String,
                         val eventId: String, val reason: String, val authIdentity: String? = null) {
    fun data() = mapOf("v" to "1", "serviceId" to serviceId,
        "botId" to botId, "threadId" to threadId, "eventId" to eventId, "reason" to reason)
    // Event identity, never thread identity alone. IDs cannot contain this separator.
    val deliveryKey get() = "$serviceId|$botId|$threadId|$eventId"
}

/** Bounded FIFO dedup. Separate instances for receipt and tap so delivery does not swallow its tap. */
interface BotPushHistory {
    fun contains(key: String): Boolean
    fun remember(key: String): Boolean
}

class BotPushDedup(private val capacity: Int = 128) : BotPushHistory {
    init { require(capacity > 0) }
    private val keys = linkedSetOf<String>()
    @Synchronized override fun contains(key: String) = key in keys
    @Synchronized override fun remember(key: String): Boolean {
        if (!keys.add(key)) return false
        while (keys.size > capacity) keys.remove(keys.first())
        return true
    }
}

/** Keep a bounded queue until navigation AND service authentication are ready. */
class BotPushRouter(
    private val knownService: (String) -> Boolean,
    private val capacity: Int = 16,
    private val handled: BotPushHistory = BotPushDedup(),
) {
    init { require(capacity > 0) }
    private val pending = linkedMapOf<String, BotPushTarget>()
    @Synchronized fun offer(data: Map<String, String>, authIdentity: String? = null): Boolean {
        if (authIdentity != null && !authIdentity.matches(Regex("[0-9a-f]{64}"))) return false
        val target = (BotPushContract.parse(data) ?: return false).copy(authIdentity = authIdentity)
        if (!knownService(target.serviceId) || handled.contains(target.deliveryKey)) return false
        pending[target.deliveryKey] = target
        while (pending.size > capacity) pending.remove(pending.keys.first())
        return true
    }
    @Synchronized fun snapshot(): List<BotPushTarget> = pending.values.toList()
    @Synchronized fun forget(deliveryKey: String, identity: String?) {
        if (pending[deliveryKey]?.authIdentity == identity) pending.remove(deliveryKey)
    }
    @Synchronized fun complete(deliveryKey: String, identity: String): Boolean {
        if (pending[deliveryKey]?.authIdentity != identity) return false
        pending.remove(deliveryKey)
        handled.remember(deliveryKey)
        return true
    }
    /** open returns true only after navigation accepted the target; never executes approval/sign-in. */
    @Synchronized fun drain(ready: (String) -> Boolean, open: (BotPushTarget) -> Boolean) {
        for ((key, target) in pending.toMap()) {
            if (!knownService(target.serviceId)) pending.remove(key)
            else if (ready(target.serviceId) && open(target)) {
                pending.remove(key)
                handled.remember(key)
            }
        }
    }
    @Synchronized fun forgetService(serviceId: String) {
        pending.entries.removeAll { it.value.serviceId == serviceId }
    }
}
