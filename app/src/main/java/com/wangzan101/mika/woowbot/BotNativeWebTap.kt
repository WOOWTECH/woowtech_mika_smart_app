package com.wangzan101.mika.woowbot

import com.wangzan101.mika.core.woowbot.push.BotPushTarget
import java.util.UUID

/** Only an opaque, one-use ticket enters the Activity intent. No target is passed to a website. */
internal object BotNativeWebTapHandoff {
    private var pending: Pair<String, BotPushTarget>? = null
    @Synchronized fun offer(target: BotPushTarget): String? {
        if (pending != null) return null
        return UUID.randomUUID().toString().also { pending = it to target }
    }
    @Synchronized fun take(ticket: String?): BotPushTarget? {
        val entry = pending ?: return null
        if (entry.first != ticket) return null
        pending = null
        return entry.second
    }
    @Synchronized fun discard(ticket: String): Boolean {
        if (pending?.first != ticket) return false
        pending = null
        return true
    }
}

/** Same origin only narrows the choices. It is not evidence of an account match. */
internal object BotNativeWebTapChoices {
    fun forOrigin(origin: String, services: List<BotService>): List<BotService> = services.filter { it.origin == origin }

    fun explicitlyClicked(captured: Boolean, delivery: String?, identity: String?, targets: List<BotPushTarget>): BotPushTarget? {
        if (!captured || delivery == null || identity == null) return null
        return targets.singleOrNull { it.deliveryKey == delivery && it.authIdentity == identity }
    }
}
