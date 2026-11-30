// WOOWTECH fork: woowtechbot's chat, the parts that are plain data or formatting (owner 2026-11-29,
// chat-settings-alignment-spec). Not part of upstream Mika; see docs-woowtech/FORK.md.
package com.wangzan101.mika.ui

import com.wangzan101.mika.chat.BotUiProfile
import java.time.Instant
import java.time.ZoneId
import java.time.temporal.ChronoUnit

/**
 * A user bubble in one conversation colour, as woowtechbot's advanced mode draws it (`cH()` in its bundle): a gradient from
 * [background] at the top right to [deep] at the bottom left, text in [ink]; [secondary] and [tertiary] are the bubble's own
 * second and third text colours. The send button uses [background] and [ink] too.
 */
internal data class BotUiBubbleColors(val background: Long, val deep: Long, val ink: Long, val secondary: Long, val tertiary: Long)

/**
 * Indexed like [BotUiAvatarColors]: the site's eleven bot colours, then pearl white, which only this app has. Every value is the
 * site's own derivation (OKLCH, `q9e`/`H9e`), computed once with the spec's bubblecolors.py rather than ported; pearl white the
 * same way. The text keeps at least 4.5:1 against the bubble (yellow is the one light enough to need dark text).
 */
internal val BotUiBubblePalette = listOf(
    BotUiBubbleColors(0xFF008739, 0xFF00674B, 0xFFFFFFFF, 0xFFFAFCFB, 0xFFFAFCFB), // green
    BotUiBubbleColors(0xFF0076D4, 0xFF3344D1, 0xFFFFFFFF, 0xFFFAFDFE, 0xFFFAFDFE), // blue
    BotUiBubbleColors(0xFFD43E3E, 0xFFB50640, 0xFFFFFFFF, 0xFFFEFCFC, 0xFFFEFCFC), // red
    BotUiBubbleColors(0xFFAF6100, 0xFF964200, 0xFFFFFFFF, 0xFFFDFCF9, 0xFFFDFCF9), // orange
    BotUiBubbleColors(0xFF8057C8, 0xFF5735C7, 0xFFFFFFFF, 0xFFF3EFFA, 0xFFF3EFFA), // purple
    BotUiBubbleColors(0xFF008094, 0xFF006183, 0xFFFFFFFF, 0xFFF8FCFC, 0xFFF8FCFC), // cyan
    BotUiBubbleColors(0xFFD03B73, 0xFFAC007E, 0xFFFFFFFF, 0xFFFEFCFD, 0xFFFEFCFD), // pink
    BotUiBubbleColors(0xFFE9B61E, 0xFFE29000, 0xFF101410, 0xFF28220E, 0xFF4A360C), // yellow
    BotUiBubbleColors(0xFF00846E, 0xFF006564, 0xFFFFFFFF, 0xFFFAFCFC, 0xFFFAFCFC), // teal
    BotUiBubbleColors(0xFFCD4826, 0xFFB11B2A, 0xFFFFFFFF, 0xFFFEFCFB, 0xFFFEFCFB), // coral
    BotUiBubbleColors(0xFF70757C, 0xFF575B63, 0xFFFFFFFF, 0xFFFBFCFC, 0xFFFBFCFC), // silver
    BotUiBubbleColors(0xFF737579, 0xFF5A5B60, 0xFFFFFFFF, 0xFFFCFCFD, 0xFFFCFCFD), // pearl white
)

/** The bubble colours of a conversation's colour, whichever palette generation its profile was saved with. */
internal fun botUiBubbleColors(profile: BotUiProfile): BotUiBubbleColors =
    BotUiBubblePalette[profile.colorIndex().coerceIn(0, BotUiBubblePalette.lastIndex)]

/** Formatting woowtechbot's chat does, apart from the UI so it can be unit tested. */
internal object BotUiFormat {
    /** The site's working timer (`x4`): "12s" under a minute, then "1m 05s"; written the same in every language. */
    fun clock(ms: Long): String {
        val s = (ms / 1000).coerceAtLeast(0)
        return if (s < 60) "${s}s" else "${s / 60}m ${(s % 60).toString().padStart(2, '0')}s"
    }

    enum class Part { Millis, Seconds, Minutes, Hours }

    /**
     * How long a turn worked, as the site writes it (`PS`): milliseconds under a second, one decimal under ten seconds ("6.3",
     * "6"), whole seconds under a minute, then minutes and seconds, then hours and minutes, leaving out a part that is zero.
     * Rounded as JavaScript does. [unit] puts one number and its unit in the UI language ("6.3 秒", "6.3s").
     */
    fun worked(ms: Long, unit: (Part, String) -> String): String {
        val e = ms.coerceAtLeast(0)
        if (e < 1000) return unit(Part.Millis, e.toString())
        val tenths = Math.round(e / 100.0)
        if (tenths < 100) return unit(Part.Seconds, if (tenths % 10 == 0L) "${tenths / 10}" else "${tenths / 10}.${tenths % 10}")
        val s = Math.round(e / 1000.0)
        if (s < 60) return unit(Part.Seconds, "$s")
        val m = s / 60
        if (m < 60) return listOfNotNull(unit(Part.Minutes, "$m"), (s % 60).takeIf { it > 0 }?.let { unit(Part.Seconds, "$it") }).joinToString(" ")
        val h = m / 60
        return listOfNotNull(unit(Part.Hours, "$h"), (m % 60).takeIf { it > 0 }?.let { unit(Part.Minutes, "$it") }).joinToString(" ")
    }

    /** A user message the site folds to 160 dp with "Show full message": more than 600 characters or more than 8 lines. */
    fun collapsible(text: String): Boolean = text.length > 600 || text.lines().size > 8

    /** Whole local days from [at] to [now] (0 today, 1 yesterday). */
    fun daysAgo(at: Long, now: Long, zone: ZoneId): Long =
        ChronoUnit.DAYS.between(Instant.ofEpochMilli(at).atZone(zone).toLocalDate(), Instant.ofEpochMilli(now).atZone(zone).toLocalDate())

    /**
     * Where the day separators go: before each turn that starts a new day, the first dated turn included. [starts] are the turns'
     * start times in epoch milliseconds, null where unknown (older turns without a run record); an undated turn never gets one
     * and does not end a day.
     */
    fun daySeparators(starts: List<Long?>, zone: ZoneId): Set<Int> {
        val out = mutableSetOf<Int>()
        var last: Long? = null
        for ((i, at) in starts.withIndex()) {
            if (at == null || at <= 0) continue
            val previous = last
            if (previous == null || daysAgo(previous, at, zone) != 0L) out += i
            last = at
        }
        return out
    }
}
