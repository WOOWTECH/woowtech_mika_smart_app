package com.wangzan101.mika.ui

import com.wangzan101.mika.chat.BotUiProfile
import com.wangzan101.mika.task.SteerNote
import com.wangzan101.mika.task.SteerState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset

/**
 * woowtechbot's chat look (owner 2026-11-29, chat-settings-alignment-spec): the user bubble's colours per conversation colour,
 * the site's duration and timer formats, the day lines and the retry rule.
 */
class BotUiFormatTest {
    private fun hex(argb: Long) = "#%06x".format(argb and 0xFFFFFF)

    private fun contrast(a: Long, b: Long): Double {
        val la = botUiLuminance(a)
        val lb = botUiLuminance(b)
        return (maxOf(la, lb) + .05) / (minOf(la, lb) + .05)
    }

    @Test fun oneBubbleForEveryConversationColour() {
        assertEquals(BotUiProfile.COLORS, BotUiBubblePalette.size)
        assertEquals(BotUiAvatarColors.size, BotUiBubblePalette.size)
        // The site's table (spec §1.2), measured on the owner's screenshot for blue: #0c69d3 top right, #1d58d2 in the middle.
        val blue = BotUiBubblePalette[1]
        assertEquals("#0076d4", hex(blue.background))
        assertEquals("#3344d1", hex(blue.deep))
        assertEquals("#ffffff", hex(blue.ink))
        assertEquals(listOf("#008739", "#00674b"), BotUiBubblePalette[0].let { listOf(hex(it.background), hex(it.deep)) })
        assertEquals(listOf("#cd4826", "#b11b2a"), BotUiBubblePalette[9].let { listOf(hex(it.background), hex(it.deep)) })
        // Yellow is the one light enough for dark text; pearl white (this app's own) is derived the same way.
        assertEquals("#101410", hex(BotUiBubblePalette[7].ink))
        assertEquals(listOf("#737579", "#5a5b60", "#ffffff"), BotUiBubblePalette[11].let { listOf(hex(it.background), hex(it.deep), hex(it.ink)) })
        assertEquals(11, BotUiBubblePalette.count { it.ink == 0xFFFFFFFF })
    }

    @Test fun bubbleTextKeepsTheSitesContrast() {
        // The site picks every bubble colour so its text reads at 4.5:1 or better (WCAG AA).
        BotUiBubblePalette.forEachIndexed { i, b -> assertTrue("colour $i: ${contrast(b.ink, b.background)}", contrast(b.ink, b.background) >= 4.5) }
    }

    @Test fun theConversationColourPicksTheBubble() {
        // A new conversation, and every profile from the six-colour generation, read as blue.
        assertEquals(BotUiBubblePalette[1], botUiBubbleColors(BotUiProfile()))
        assertEquals(BotUiBubblePalette[7], botUiBubbleColors(BotUiProfile(color = 7, palette = 2)))
        assertEquals(BotUiBubblePalette[11], botUiBubbleColors(BotUiProfile(color = 11, palette = 2)))
        // The old teal (1) is the new teal (8).
        assertEquals(BotUiBubblePalette[8], botUiBubbleColors(BotUiProfile(color = 1)))
    }

    @Test fun workingTimerAsTheSiteWritesIt() {
        assertEquals("0s", BotUiFormat.clock(0))
        assertEquals("0s", BotUiFormat.clock(-5))
        assertEquals("12s", BotUiFormat.clock(12_400))
        assertEquals("59s", BotUiFormat.clock(59_999))
        assertEquals("1m 00s", BotUiFormat.clock(60_000))
        assertEquals("1m 05s", BotUiFormat.clock(65_900))
        assertEquals("62m 05s", BotUiFormat.clock(3_725_000))
    }

    private val english: (BotUiFormat.Part, String) -> String = { part, n ->
        n + when (part) {
            BotUiFormat.Part.Millis -> "ms"
            BotUiFormat.Part.Seconds -> "s"
            BotUiFormat.Part.Minutes -> "m"
            BotUiFormat.Part.Hours -> "h"
        }
    }

    private val chinese: (BotUiFormat.Part, String) -> String = { part, n ->
        n + when (part) {
            BotUiFormat.Part.Millis -> " 毫秒"
            BotUiFormat.Part.Seconds -> " 秒"
            BotUiFormat.Part.Minutes -> " 分鐘"
            BotUiFormat.Part.Hours -> " 小時"
        }
    }

    @Test fun workedForAsTheSiteWritesIt() {
        fun en(ms: Long) = BotUiFormat.worked(ms, english)
        assertEquals("0ms", en(0))
        assertEquals("450ms", en(450))
        assertEquals("999ms", en(999))
        // One decimal under ten seconds, a whole number when the tenth is 0; rounded half up as JavaScript does.
        assertEquals("1s", en(1_000))
        assertEquals("6.3s", en(6_300))
        assertEquals("6s", en(6_049))
        assertEquals("6.1s", en(6_050))
        assertEquals("9.9s", en(9_949))
        assertEquals("10s", en(9_950))
        assertEquals("45s", en(45_400))
        // From a minute: minutes and seconds, the zero part left out; from an hour: hours and minutes.
        assertEquals("1m", en(59_500))
        assertEquals("1m 5s", en(65_000))
        assertEquals("59m 59s", en(3_599_000))
        assertEquals("1h", en(3_600_000))
        assertEquals("1h 2m", en(3_725_000))
        fun zh(ms: Long) = BotUiFormat.worked(ms, chinese)
        assertEquals("6.3 秒", zh(6_300))
        assertEquals("120 毫秒", zh(120))
        assertEquals("1 分鐘 5 秒", zh(65_000))
        assertEquals("2 小時 5 分鐘", zh(7_500_000))
    }

    @Test fun longMessagesFold() {
        assertFalse(BotUiFormat.collapsible("a".repeat(600)))
        assertTrue(BotUiFormat.collapsible("a".repeat(601)))
        assertFalse(BotUiFormat.collapsible((1..8).joinToString("\n")))
        assertTrue(BotUiFormat.collapsible((1..9).joinToString("\n")))
    }

    @Test fun dayLinesBeforeEachDaysFirstTurn() {
        val zone = ZoneId.of("Asia/Taipei")
        fun at(day: Int, hour: Int) = LocalDateTime.of(2026, 11, day, hour, 47).atZone(zone).toInstant().toEpochMilli()
        val starts = listOf(null, at(27, 10), at(27, 23), null, at(28, 0), at(28, 19), at(29, 9))
        assertEquals(setOf(1, 4, 6), BotUiFormat.daySeparators(starts, zone))
        // Nothing dated, nothing to separate; the first dated turn always opens its day.
        assertEquals(emptySet<Int>(), BotUiFormat.daySeparators(listOf(null, null, 0L), zone))
        assertEquals(setOf(2), BotUiFormat.daySeparators(listOf(null, 0L, at(29, 9)), zone))
        // Days are local: 23:59 and 00:01 in Taipei are two days, though the same UTC day.
        val late = LocalDateTime.of(2026, 11, 28, 23, 59).atZone(zone).toInstant().toEpochMilli()
        val early = LocalDateTime.of(2026, 11, 29, 0, 1).atZone(zone).toInstant().toEpochMilli()
        assertEquals(setOf(0, 1), BotUiFormat.daySeparators(listOf(late, early), zone))
        assertEquals(setOf(0), BotUiFormat.daySeparators(listOf(late, early), ZoneOffset.UTC))
        assertEquals(0L, BotUiFormat.daysAgo(at(29, 9), at(29, 22), zone))
        assertEquals(1L, BotUiFormat.daysAgo(at(28, 23), at(29, 1), zone))
        assertEquals(2L, BotUiFormat.daysAgo(at(27, 12), at(29, 1), zone))
    }

    @Test fun retryOnlySendsPlainWordsAgain() {
        fun ex(goal: String, status: ExchangeStatus) = Exchange(goal, emptyList(), status, live = false)
        assertTrue(botUiRetryable(ex("黎曼假設", ExchangeStatus.Failed("usage limit"))))
        assertFalse(botUiRetryable(ex("關燈", ExchangeStatus.Cancelled())))
        assertTrue(botUiRetryable(ex("關燈", ExchangeStatus.Cancelled("已執行的操作"))))
        assertFalse(botUiRetryable(ex("黎曼假設", ExchangeStatus.Done("答案", null))))
        assertFalse(botUiRetryable(ex(" ", ExchangeStatus.Failed("x"))))
        // A message that carried files is not sent again without them.
        assertFalse(botUiRetryable(ex("看這個\n附件:/workspace/inbox/a.pdf(1 KB)", ExchangeStatus.Failed("x"))))
    }

    @Test fun retryRejectsEverySteerStateAndAnUnfinishedStopSummary() {
        for (status in listOf(ExchangeStatus.Failed("failed"), ExchangeStatus.Cancelled())) {
            for (steerState in SteerState.values()) {
                val ex = Exchange("original", emptyList(), status, live = false,
                    steers = listOf(SteerNote("s", "correction", steerState)))
                assertFalse("$status / $steerState", botUiRetryable(ex))
            }
        }
        assertFalse(botUiRetryable(Exchange("original", emptyList(), ExchangeStatus.Cancelled(summarizing = true), live = true)))
        assertFalse(botUiRetryable(Exchange("original", emptyList(), ExchangeStatus.Cancelled("partial summary", true), live = true)))
        assertTrue(botUiRetryable(Exchange("original", emptyList(), ExchangeStatus.Cancelled("completed summary"), live = true)))
    }
}
