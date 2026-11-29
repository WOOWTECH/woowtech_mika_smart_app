// WOOWTECH fork: the chat page in woowtechbot's look, advanced mode (owner 2026-11-29, chat-settings-alignment-spec §2).
// Not part of upstream Mika; see docs-woowtech/FORK.md. Only the Direct WOOWTECH build draws these (botUiEnabled).
package com.wangzan101.mika.ui

import android.net.Uri
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.StartOffset
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.LinearGradientShader
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathOperation
import androidx.compose.ui.graphics.Shader
import androidx.compose.ui.graphics.ShaderBrush
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.addOutline
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.wangzan101.mika.R
import com.wangzan101.mika.chat.BotUiProfile
import com.wangzan101.mika.chat.SharedFile
import com.wangzan101.mika.ui.components.DirectionalIcon
import com.wangzan101.mika.ui.components.fade
import com.wangzan101.mika.ui.theme.MikaColors
import com.wangzan101.mika.ui.theme.MikaIcons
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.theme.MikaType
import com.wangzan101.mika.ui.viewer.ViewerKinds
import java.util.Date

/** The current conversation's name and colour: the composer's placeholder, the user bubbles, the send button, the work row. */
internal data class BotUiChatLook(val name: String, val profile: BotUiProfile) {
    val bubble: BotUiBubbleColors get() = botUiBubbleColors(profile)
}

/** Provided by the chat page in the woowtech build; null elsewhere (and the parts fall back to the blue default). */
internal val LocalBotUiChatLook = compositionLocalOf<BotUiChatLook?> { null }

/**
 * woowtechbot's corner radii on a phone: Midnight has its phone set (2xl 22, xl 18, lg 12), Daylight keeps the desktop values
 * (16, 12, 8), so the same part is rounder in dark mode (spec §0).
 */
internal object BotUiRadius {
    fun bubble(c: MikaColors): Dp = if (c.isDark) 22.dp else 16.dp
    fun card(c: MikaColors): Dp = if (c.isDark) 18.dp else 12.dp
    fun lg(c: MikaColors): Dp = if (c.isDark) 12.dp else 8.dp
}

/** The site's chat type, in the brand's Latin font. Message text keeps its full 26.25 line as CSS does (no trimming). */
internal object BotUiType {
    private val cssLines = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None)
    val Message = TextStyle(fontSize = 15.sp, lineHeight = 26.25.sp, fontFamily = MikaType.font, lineHeightStyle = cssLines)
    val Body14 = TextStyle(fontSize = 14.sp, lineHeight = 21.sp, fontFamily = MikaType.font)
    val Body13 = TextStyle(fontSize = 13.sp, lineHeight = 18.sp, fontFamily = MikaType.font)
    val Medium13 = TextStyle(fontSize = 13.sp, lineHeight = 18.sp, fontWeight = FontWeight.Medium, fontFamily = MikaType.font)
    val Small12 = TextStyle(fontSize = 12.sp, lineHeight = 16.sp, fontFamily = MikaType.font)
    val Medium12 = TextStyle(fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Medium, fontFamily = MikaType.font)
    val Tiny11 = TextStyle(fontSize = 11.sp, lineHeight = 15.sp, fontFamily = MikaType.font)
    val Mono12 = TextStyle(fontSize = 12.sp, lineHeight = 16.sp, fontFamily = FontFamily.Monospace)
    val Title15 = TextStyle(fontSize = 15.sp, lineHeight = 22.sp, fontWeight = FontWeight.Medium, fontFamily = MikaType.font)
    val Button14 = TextStyle(fontSize = 14.sp, lineHeight = 20.sp, fontFamily = MikaType.font)
}

/**
 * CSS `linear-gradient(to bottom left, from, to)`: 0 % on the line through the top-right corner, 100 % through the bottom-left
 * one, the gradient running across the other diagonal, so a wide bubble shades mostly from top to bottom as on the site.
 */
internal class CornerGradient(private val from: Color, private val to: Color) : ShaderBrush() {
    override fun createShader(size: Size): Shader {
        val w = size.width
        val h = size.height
        val l2 = w * w + h * h
        if (l2 <= 0f) return LinearGradientShader(Offset.Zero, Offset(0f, 1f), listOf(from, to))
        val k = w * h / l2
        return LinearGradientShader(Offset(w / 2 + h * k, h / 2 - w * k), Offset(w / 2 - h * k, h / 2 + w * k), listOf(from, to))
    }

    override fun equals(other: Any?) = other is CornerGradient && other.from == from && other.to == to
    override fun hashCode() = 31 * from.hashCode() + to.hashCode()
}

/** The bubble's `inset 0 1px #ffffff29`: a 1 dp light line along the top edge, following the corners. */
internal fun Modifier.topHighlight(shape: Shape, color: Color): Modifier = drawWithCache {
    val outer = Path().apply { addOutline(shape.createOutline(size, layoutDirection, this@drawWithCache)) }
    val lower = Path().apply {
        addOutline(shape.createOutline(size, layoutDirection, this@drawWithCache))
        translate(Offset(0f, 1.dp.toPx()))
    }
    val band = Path().apply { op(outer, lower, PathOperation.Difference) }
    onDrawWithContent {
        drawContent()
        drawPath(band, color)
    }
}

/** At most min([max], [fraction] of the column), hugging its content: the site's `max-w-[min(560px,80%)]`. */
internal fun Modifier.hugAtMost(fraction: Float = .8f, max: Dp = 560.dp): Modifier = layout { measurable, constraints ->
    val limit = minOf(if (constraints.hasBoundedWidth) (constraints.maxWidth * fraction).toInt() else Int.MAX_VALUE, max.roundToPx())
    val placeable = measurable.measure(constraints.copy(minWidth = 0, maxWidth = limit.coerceAtLeast(0)))
    layout(placeable.width, placeable.height) { placeable.placeRelative(0, 0) }
}

/** Exactly min([max], [fraction] of the column) wide: the file list's `w-[min(544px,70%)]`. */
internal fun Modifier.widthAtMost(fraction: Float, max: Dp): Modifier = layout { measurable, constraints ->
    val width = minOf(if (constraints.hasBoundedWidth) (constraints.maxWidth * fraction).toInt() else Int.MAX_VALUE, max.roundToPx())
        .coerceAtLeast(constraints.minWidth)
    val placeable = measurable.measure(Constraints(width, width, constraints.minHeight, constraints.maxHeight))
    layout(placeable.width, placeable.height) { placeable.placeRelative(0, 0) }
}

/** The user bubble's colours for the current conversation (blue when nothing is provided). */
@Composable
internal fun botUiBubble(): BotUiBubbleColors = LocalBotUiChatLook.current?.bubble ?: BotUiBubblePalette[1]

/** A duration as the site writes it ("6.3 秒", "1 分鐘 5 秒"; "6.3s", "1m 5s"), see [BotUiFormat.worked]. */
@Composable
internal fun botUiDuration(ms: Long): String {
    val units = mapOf(
        BotUiFormat.Part.Millis to stringResource(R.string.bot_ui_dur_ms, "\u0000"),
        BotUiFormat.Part.Seconds to stringResource(R.string.bot_ui_dur_s, "\u0000"),
        BotUiFormat.Part.Minutes to stringResource(R.string.bot_ui_dur_m, "\u0000"),
        BotUiFormat.Part.Hours to stringResource(R.string.bot_ui_dur_h, "\u0000"),
    )
    return BotUiFormat.worked(ms) { part, n -> units.getValue(part).replace("\u0000", n) }
}

/** `ui-pill`: at least 28 tall, fully round, a 40 % hairline, panel colour, 13/500 secondary text, 2 x 12 inside, 8 between. */
@Composable
internal fun BotUiPill(
    modifier: Modifier = Modifier,
    onClick: (() -> Unit)? = null,
    onClickLabel: String? = null,
    content: @Composable RowScope.() -> Unit,
) {
    val c = MikaTheme.colors
    Row(
        modifier.heightIn(min = 28.dp).clip(CircleShape).background(c.panel).border(1.dp, c.hair.fade(.4f), CircleShape)
            .then(if (onClick != null) Modifier.clickable(onClickLabel = onClickLabel, role = Role.Button, onClick = onClick) else Modifier)
            .padding(horizontal = 12.dp, vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        content = content,
    )
}

/** An outlined pill ("重試"): 28 tall, a 1 dp outline, the text and a 12 dp icon in [color]. */
@Composable
internal fun BotUiOutlinePill(text: String, icon: ImageVector?, color: Color, outline: Color, onClick: () -> Unit, modifier: Modifier = Modifier) {
    Row(
        modifier.heightIn(min = 28.dp).clip(CircleShape).border(1.dp, outline, CircleShape)
            .clickable(role = Role.Button, onClick = onClick).padding(horizontal = 10.dp, vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        if (icon != null) Icon(icon, null, Modifier.size(12.dp), tint = color)
        Text(text, style = BotUiType.Medium13, color = color, maxLines = 1)
    }
}

/**
 * The line under a finished turn (`digest-chip`): a 12 dp clipboard, "工作了 6.3 秒 · …" in 12/500 secondary (cut when long; a tap
 * opens this app's step list, [onToggle]) and "查看執行過程" in the accent ([onTrace]); a pill at least 22 tall with a 40 %
 * hairline on the panel colour, 2 x 8 inside.
 */
@Composable
internal fun BotUiDigestChip(text: String?, onToggle: (() -> Unit)?, toggleLabel: String?, onTrace: (() -> Unit)?) {
    if (text == null && onTrace == null) return
    val c = MikaTheme.colors
    Row(
        Modifier.widthIn(max = 520.dp).heightIn(min = 24.dp).clip(CircleShape).background(c.panel).border(1.dp, c.hair.fade(.4f), CircleShape)
            .padding(horizontal = 8.dp, vertical = 2.dp).testTag("bot_ui_digest"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Icon(MikaIcons.ClipboardList, null, Modifier.size(12.dp), tint = c.ink2)
        if (text != null) Text(
            text,
            Modifier.weight(1f, fill = false)
                .then(if (onToggle != null) Modifier.clickable(onClickLabel = toggleLabel, onClick = onToggle) else Modifier),
            style = BotUiType.Medium12, color = c.ink2, maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
        if (onTrace != null) Text(
            stringResource(R.string.bot_ui_view_trace),
            Modifier.clickable(role = Role.Button, onClick = onTrace).testTag("bot_ui_view_trace"),
            style = BotUiType.Medium12, color = c.accent, maxLines = 1, softWrap = false,
        )
    }
}

/** The site's three pulsing 3.5 dp dots (a step in progress); still when [animate] is off. */
@Composable
internal fun BotUiPulseDots(color: Color, animate: Boolean) {
    val transition = if (animate) rememberInfiniteTransition(label = "dots") else null
    Row(Modifier.size(width = 16.dp, height = 13.dp), horizontalArrangement = Arrangement.spacedBy(2.dp), verticalAlignment = Alignment.CenterVertically) {
        for (i in 0 until 3) {
            val alpha = transition?.animateFloat(
                .3f, 1f, infiniteRepeatable(tween(600), RepeatMode.Reverse, StartOffset(i * 200)), label = "dot$i",
            )?.value ?: 1f
            Box(Modifier.size(3.5.dp).graphicsLayer { this.alpha = alpha }.background(color, CircleShape))
        }
    }
}

/** How one step stands: done (tick), in progress (dots), waiting for you, failed (cross and red text), stopped there. */
internal enum class BotUiStepMark { Done, Running, Paused, Failed, Stopped }

/**
 * The tool steps of a turn, as the site lists them in advanced mode: one row each. While a turn runs only the latest
 * [ChatCopy.VISIBLE_STEPS] are listed and a `ui-pill` "顯示每個步驟" shows the rest. A step with actions opens to them.
 */
@Composable
internal fun BotUiSteps(steps: List<StepRow>, actions: Map<Int, List<StepAction>>, live: Boolean, paused: Boolean, reduceMotion: Boolean) {
    var all by rememberSaveable { mutableStateOf(!live) }
    val expanded = remember { mutableStateMapOf<Int, Boolean>() }
    val hidden = if (all) 0 else (steps.size - ChatCopy.VISIBLE_STEPS).coerceAtLeast(0)
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (hidden > 0) BotUiPill(onClick = { all = true }) {
            Text(stringResource(R.string.bot_ui_show_steps), style = BotUiType.Medium13, color = MikaTheme.colors.ink2)
        }
        steps.drop(hidden).forEachIndexed { i, row ->
            val key = hidden + i
            val last = key == steps.lastIndex
            val mark = when {
                row.subtitle.isNotEmpty() -> BotUiStepMark.Failed
                live && last && paused -> BotUiStepMark.Paused
                live && last && row.state == StepState.Run -> BotUiStepMark.Running
                last && row.state == StepState.Dim -> BotUiStepMark.Stopped
                else -> BotUiStepMark.Done
            }
            val open = expanded[key] == true
            BotUiStepRow(row.text, mark, actions[row.step].orEmpty(), open, reduceMotion) { expanded[key] = !open }
        }
    }
}

/**
 * One step: hugging its text (at most 480), 18 / 12 corners, a 40 % hairline on the panel colour, at least 32 tall, 12 x 6 inside,
 * 8 between; the state mark, the name in 13/500 (red when it failed), and a 13 dp arrow turned 90° while open. Open, its actions
 * follow in 12 dp monospace on the inset colour.
 */
@Composable
private fun BotUiStepRow(text: String, mark: BotUiStepMark, actions: List<StepAction>, open: Boolean, reduceMotion: Boolean, onToggle: () -> Unit) {
    val c = MikaTheme.colors
    val shape = RoundedCornerShape(BotUiRadius.card(c))
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val failed = mark == BotUiStepMark.Failed
    Column(
        Modifier.widthIn(max = 560.dp).heightIn(min = 32.dp).clip(shape).background(c.panel).border(1.dp, c.hair.fade(.4f), shape)
            .then(
                if (actions.isNotEmpty()) {
                    Modifier.clickable(onClickLabel = stringResource(if (open) R.string.collapse else R.string.chat_expand_steps), onClick = onToggle)
                } else Modifier,
            )
            .padding(horizontal = 12.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.Center,
    ) {
        Row(Modifier.heightIn(min = 20.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            when (mark) {
                BotUiStepMark.Running -> BotUiPulseDots(c.ink2, animate = !reduceMotion)
                BotUiStepMark.Paused -> BotUiPulseDots(c.warn, animate = false)
                BotUiStepMark.Failed -> Icon(MikaIcons.Close, null, Modifier.size(13.dp), tint = c.bad)
                BotUiStepMark.Stopped -> Icon(MikaIcons.Check, null, Modifier.size(13.dp), tint = c.ink3)
                BotUiStepMark.Done -> Icon(MikaIcons.Check, null, Modifier.size(13.dp), tint = c.ok)
            }
            Text(
                text, Modifier.weight(1f, fill = false).widthIn(max = 480.dp), style = BotUiType.Medium13,
                color = if (failed) c.bad else c.ink, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            if (actions.isNotEmpty()) DirectionalIcon(
                MikaIcons.Chevron, null, Modifier.size(13.dp).graphicsLayer { rotationZ = if (open) if (rtl) -90f else 90f else 0f }, tint = c.ink3,
            )
        }
        if (open) Column(
            Modifier.padding(top = 6.dp).clip(RoundedCornerShape(8.dp)).background(c.inset).padding(horizontal = 8.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            actions.forEach { a -> Text(ChatCopy.actionLine(a), style = BotUiType.Mono12, color = if (a.failed) c.bad else c.ink2) }
        }
    }
}

/**
 * The work row at the end of a running turn: the conversation's 36 dp avatar, then "工作中" (13, secondary), " · ", the timer
 * ("12s", "1m 05s"; 12, tertiary, tabular figures) and " · " what it is doing now (13, cut when long).
 */
@Composable
internal fun BotUiWorkRow(label: String, elapsed: Long?, now: String?) {
    val c = MikaTheme.colors
    val profile = LocalBotUiChatLook.current?.profile ?: BotUiProfile()
    Row(Modifier.fillMaxWidth().testTag("bot_ui_work_row"), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        BotUiAvatar(profile, Modifier.size(36.dp))
        Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
            Text(label, style = BotUiType.Body13, color = c.ink2, maxLines = 1)
            if (elapsed != null) {
                Text(" · ", style = BotUiType.Small12, color = c.ink3)
                Text(BotUiFormat.clock(elapsed), style = BotUiType.Small12.copy(fontFeatureSettings = "tnum"), color = c.ink3, maxLines = 1)
            }
            if (!now.isNullOrBlank()) {
                Text(" · ", style = BotUiType.Small12, color = c.ink3)
                Text(now, Modifier.weight(1f, fill = false), style = BotUiType.Body13, color = c.ink2, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

/**
 * The error card: at the start, hugging its text (at most min(560, 80 %)), 18 / 12 corners, danger at 10 % with a 30 % outline,
 * 14 x 10 inside; a 15 dp warning triangle, then the error itself as the body (14, danger, 1.5 lines); [onRetry] adds the
 * outlined "重試" pill.
 */
@Composable
internal fun BotUiErrorCard(message: String, onRetry: (() -> Unit)?) {
    val c = MikaTheme.colors
    val shape = RoundedCornerShape(BotUiRadius.card(c))
    Column(
        Modifier.hugAtMost().clip(shape).background(c.bad.fade(.1f)).border(1.dp, c.bad.fade(.3f), shape)
            .padding(horizontal = 14.dp, vertical = 10.dp).testTag("bot_ui_error_card"),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Icon(MikaIcons.Warning, null, Modifier.padding(top = 1.dp).size(15.dp), tint = c.bad)
            Text(message, style = BotUiType.Body14, color = c.bad)
        }
        if (onRetry != null) BotUiOutlinePill(
            stringResource(R.string.bot_ui_retry), MikaIcons.Refresh, c.bad, c.bad.fade(.3f), onRetry,
            Modifier.padding(top = 8.dp, start = 23.dp),
        )
    }
}

/** The day line before a day's first message: "今天 下午7:47", centred, 13 in the secondary ink. */
@Composable
internal fun BotUiDaySeparator(at: Long) {
    val locale = LocalConfiguration.current.locales[0]
    val now = remember { System.currentTimeMillis() }
    val day = when (BotUiFormat.daysAgo(at, now, java.time.ZoneId.systemDefault())) {
        0L -> stringResource(R.string.bot_ui_today)
        1L -> stringResource(R.string.bot_ui_yesterday)
        else -> remember(at, locale) { android.icu.text.DateFormat.getInstanceForSkeleton("MMMdEEE", locale).format(Date(at)) }
    }
    val time = remember(at, locale) { android.icu.text.DateFormat.getInstanceForSkeleton("jmm", locale).format(Date(at)) }
    Text(
        "$day $time", Modifier.fillMaxWidth().testTag("bot_ui_day"), style = BotUiType.Body13, color = MikaTheme.colors.ink2,
        textAlign = TextAlign.Center,
    )
}

/**
 * "跳至最新": a 36 dp circle on the raised colour with a 40 % hairline and a soft shadow, an 18 dp arrow; it pops in when the
 * chat is not following the latest message.
 */
@Composable
internal fun BotUiJumpToLatest(visible: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val reduce = MikaTheme.reduceMotion
    AnimatedVisibility(
        visible, modifier,
        enter = if (reduce) fadeIn(tween(0)) else fadeIn(tween(200)) + scaleIn(tween(200), initialScale = .96f),
        exit = if (reduce) fadeOut(tween(0)) else fadeOut(tween(150)) + scaleOut(tween(150), targetScale = .96f),
    ) {
        val c = MikaTheme.colors
        val label = stringResource(R.string.bot_ui_jump_latest)
        Box(Modifier.size(48.dp).clip(CircleShape).clickable(role = Role.Button, onClickLabel = label, onClick = onClick)
            .semantics { contentDescription = label }.testTag("bot_ui_jump_latest"), contentAlignment = Alignment.Center) {
            Box(
                Modifier.size(36.dp).shadow(6.dp, CircleShape, clip = false, ambientColor = Color.Black.copy(alpha = .18f), spotColor = Color.Black.copy(alpha = .18f))
                    .background(c.fill, CircleShape).border(1.dp, c.hair.fade(.4f), CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                Icon(MikaIcons.ArrowDown, null, Modifier.size(18.dp), tint = c.ink)
            }
        }
    }
}

/**
 * A reply's files under its text: min(544, 70 %) wide, rows 6 apart, each at least 40 tall with 18 / 12 corners and a 25 %
 * hairline on no fill, 10 x 8 inside: a 14 dp file icon, the name in 12 (cut), and "open ↗" for what the app can show or a
 * download mark for the rest (13 dp).
 */
@Composable
internal fun BotUiFileRows(files: List<SharedFile>, onOpen: (SharedFile) -> Unit) {
    val c = MikaTheme.colors
    val shape = RoundedCornerShape(BotUiRadius.card(c))
    val open = stringResource(R.string.chat_open)
    Column(Modifier.widthAtMost(.7f, 544.dp).testTag("bot_ui_files"), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        for (f in files) {
            val viewable = remember(f.name) { ViewerKinds.of(null, f.name) != null }
            Row(
                Modifier.fillMaxWidth().heightIn(min = 40.dp).clip(shape).border(1.dp, c.hair.fade(.25f), shape)
                    .clickable(onClickLabel = open, role = Role.Button) { onOpen(f) }
                    .padding(horizontal = 10.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(MikaIcons.Doc, null, Modifier.size(14.dp), tint = c.ink2)
                Text(f.name, Modifier.weight(1f), style = BotUiType.Small12, color = c.ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Icon(if (viewable) MikaIcons.External else MikaIcons.Download, null, Modifier.size(13.dp), tint = c.ink2)
            }
        }
    }
}

/**
 * An information card like the site's routine card ("已設定：…"): at most 640 wide, 18 / 12 corners, a 45 % hairline on the card
 * colour, 14 x 10 inside; a 14 dp icon and the 13/500 title, then under it (4 below, 22 in) a 12 sp line of status and actions.
 */
@Composable
internal fun BotUiInfoCard(
    icon: ImageVector,
    iconTint: Color,
    title: String,
    modifier: Modifier = Modifier,
    titleStyle: TextStyle = BotUiType.Medium13,
    below: (@Composable RowScope.() -> Unit)? = null,
) {
    val c = MikaTheme.colors
    val shape = RoundedCornerShape(BotUiRadius.card(c))
    Column(
        modifier.widthIn(max = 640.dp).fillMaxWidth().clip(shape).background(c.surface).border(1.dp, c.hair.fade(.45f), shape)
            .padding(horizontal = 14.dp, vertical = 10.dp),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Icon(icon, null, Modifier.padding(top = 2.dp).size(14.dp), tint = iconTint)
            Text(title, Modifier.weight(1f), style = titleStyle, color = c.ink)
        }
        if (below != null) Row(
            Modifier.padding(top = 4.dp, start = 22.dp).fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            content = below,
        )
    }
}

/** An action in an information card's last line: 12/500, 2 x 6 inside, 6 dp corners; the accent for the leading action. */
@Composable
internal fun BotUiInfoAction(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, accent: Boolean = false, color: Color? = null) {
    val c = MikaTheme.colors
    Text(
        text, modifier.clip(RoundedCornerShape(6.dp)).clickable(role = Role.Button, onClick = onClick).padding(horizontal = 6.dp, vertical = 2.dp),
        style = BotUiType.Medium12, color = color ?: if (accent) c.accent else c.ink2, maxLines = 1,
    )
}

/** "N 個步驟" for the digest chip. */
@Composable
internal fun botUiSteps(n: Int): String = pluralStringResource(R.plurals.bot_ui_step_count, n, n)

/** Opens an exported file the way the chat always has (the app's viewer, or another app). */
internal fun botUiOpen(context: android.content.Context, f: SharedFile) =
    com.wangzan101.mika.ui.viewer.FileViewer.open(context, Uri.parse(f.uri), f.name)
