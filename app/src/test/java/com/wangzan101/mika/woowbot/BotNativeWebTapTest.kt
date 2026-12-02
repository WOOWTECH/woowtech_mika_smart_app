package com.wangzan101.mika.woowbot

import com.wangzan101.mika.core.woowbot.push.BotPushTarget
import org.junit.Assert.*
import org.junit.Test
import java.util.UUID

class BotNativeWebTapTest {
    private val target = BotPushTarget("native", "bot", "thread", "event", "attention", "a".repeat(64))

    @Test fun onlyExactExplicitClickMaySelectThePendingTarget() {
        val choices = BotNativeWebTapChoices
        assertEquals(target, choices.explicitlyClicked(true, target.deliveryKey, target.authIdentity, listOf(target)))
        assertNull(choices.explicitlyClicked(false, target.deliveryKey, target.authIdentity, listOf(target)))
        assertNull(choices.explicitlyClicked(true, target.deliveryKey, "b".repeat(64), listOf(target)))
        assertNull(choices.explicitlyClicked(true, "other", target.authIdentity, listOf(target)))
        assertNull(choices.explicitlyClicked(true, target.deliveryKey, null, listOf(target)))
        assertNull(choices.explicitlyClicked(true, target.deliveryKey, target.authIdentity, listOf(target, target)))
    }

    @Test fun sameOriginOnlyFiltersChoicesAndDoesNotPickOrMergeAccounts() {
        fun service(name: String, origin: String) = BotService(UUID.randomUUID().toString(), name, origin)
        val one = service("Account one", "https://bot.example")
        val two = service("Account two", "https://bot.example")
        val elsewhere = service("Other", "https://other.example")
        assertEquals(listOf(one, two), BotNativeWebTapChoices.forOrigin("https://bot.example", listOf(one, elsewhere, two)))
        assertTrue(BotNativeWebTapChoices.forOrigin("https://absent.example", listOf(one, two)).isEmpty())
        assertNotEquals(one.profileId, two.profileId)
    }

    @Test fun handoffIsOpaqueSingleUseAndNeverOverwritesAPendingTap() {
        val ticket = requireNotNull(BotNativeWebTapHandoff.offer(target))
        assertFalse(ticket.contains(target.botId))
        assertNull(BotNativeWebTapHandoff.offer(target.copy(eventId = "other")))
        assertNull(BotNativeWebTapHandoff.take("bad-ticket"))
        assertEquals(target, BotNativeWebTapHandoff.take(ticket))
        assertNull(BotNativeWebTapHandoff.take(ticket))
        val discarded = requireNotNull(BotNativeWebTapHandoff.offer(target))
        assertTrue(BotNativeWebTapHandoff.discard(discarded))
        assertFalse(BotNativeWebTapHandoff.discard(discarded))
        assertNull(BotNativeWebTapHandoff.take(discarded))
    }
}
