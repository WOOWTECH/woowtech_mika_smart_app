// WOOWTECH fork: woowtechbot's settings language for this app's settings pages (owner 2026-11-29,
// chat-settings-alignment-spec §3). Not part of upstream Mika; see docs-woowtech/FORK.md.
package com.wangzan101.mika.ui.components

import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.wangzan101.mika.R
import com.wangzan101.mika.ui.theme.MikaColors
import com.wangzan101.mika.ui.theme.MikaIcons
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.theme.MikaType

/**
 * True inside the woowtech settings sheet: the shared page parts ([GroupLabel], [GroupCard], [ListRow], [RowValue],
 * [MikaSwitch], [MikaButton], [InputRow], [StateCard], [FooterNote] …) draw woowtechbot's settings look (spec §3.1, §3.3)
 * instead of their own, so every settings page changes at once. Everywhere else, and in every other brand, it is false.
 */
val LocalSettingsLook = staticCompositionLocalOf { false }

/**
 * A page shown inside the settings sheet: its header shows "‹ [backLabel]" (or only the title at the [root]), and ✕ runs
 * [onClose], which closes the whole sheet. [bottomInset]: the sheet reaches the screen bottom (phone), so the page keeps clear of
 * the navigation bar. [drag] is the sheet's drag-down-to-close gesture, which the header carries.
 */
data class SettingsSheetPage(
    val root: Boolean,
    val backLabel: String,
    val onClose: () -> Unit,
    val bottomInset: Boolean = true,
    val drag: Modifier = Modifier,
)

val LocalSettingsSheetPage = compositionLocalOf<SettingsSheetPage?> { null }

/** The colour at [fraction] of its own alpha, as Tailwind's `color/40` mixes a colour that already has an alpha. */
fun Color.fade(fraction: Float): Color = copy(alpha = alpha * fraction)

/** Settings cards: 12 dp corners on every width (`.settings-card`). */
val SettingsCardShape = RoundedCornerShape(12.dp)

/** `--radius-lg`: 12 on the phone Midnight set, 8 on Daylight (its desktop value). */
fun MikaColors.radiusLg(): Dp = if (isDark) 12.dp else 8.dp

/** The settings look's type (spec §3.1); every style in the brand's Latin font. */
object SettingsType {
    val Title = TextStyle(fontSize = 14.sp, lineHeight = 20.sp, fontWeight = FontWeight.Normal, fontFamily = MikaType.font)
    val Sub = TextStyle(fontSize = 13.sp, lineHeight = 18.sp, fontWeight = FontWeight.Normal, fontFamily = MikaType.font)
    val Note = TextStyle(fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Normal, fontFamily = MikaType.font)
    val Section = TextStyle(fontSize = 13.sp, lineHeight = 18.sp, fontWeight = FontWeight.Medium, fontFamily = MikaType.font)
    val Value = TextStyle(fontSize = 13.sp, lineHeight = 20.sp, fontWeight = FontWeight.Normal, fontFamily = MikaType.font)
    val Button = TextStyle(fontSize = 13.sp, lineHeight = 20.sp, fontWeight = FontWeight.Medium, fontFamily = MikaType.font)
    val Header = TextStyle(fontSize = 16.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold, fontFamily = MikaType.font)
    val Label = TextStyle(fontSize = 11.sp, lineHeight = 16.sp, fontWeight = FontWeight.Medium, fontFamily = MikaType.font)
}

@Composable
@ReadOnlyComposable
internal fun settingsLook(): Boolean = LocalSettingsLook.current

/**
 * The sheet's 48 dp header. At the root: the title at the start (16 from the edge) and ✕. On a sub-page: "‹ 設定" (16 dp arrow,
 * 13/500 secondary, a 32 dp pill), the title centred and cut at the full width less 224, and ✕; a title too long for that keeps
 * only the arrow and is cut at the width less 96. ✕ is a 32 dp circle with a 16 dp cross in the secondary ink.
 */
@Composable
fun SettingsSheetHeader(
    title: String,
    onBack: (() -> Unit)?,
    page: SettingsSheetPage,
    right: (@Composable RowScope.() -> Unit)? = null,
) {
    val c = MikaTheme.colors
    val closeLabel = stringResource(R.string.bot_ui_settings_close)
    BoxWithConstraints(Modifier.fillMaxWidth().height(48.dp).then(page.drag).padding(horizontal = 8.dp).testTag("bot_settings_header")) {
        val back = onBack.takeIf { !page.root }
        if (back == null) {
            Text(
                title, Modifier.align(Alignment.CenterStart).padding(start = 8.dp, end = 48.dp).semantics { heading() },
                style = SettingsType.Header, color = c.ink, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        } else {
            val measurer = rememberTextMeasurer()
            val density = LocalDensity.current
            val compact = remember(title, maxWidth, measurer, density) {
                measurer.measure(title, SettingsType.Header, maxLines = 1).size.width > with(density) { (maxWidth - 224.dp).toPx() }
            }
            val backTo = stringResource(R.string.bot_ui_settings_back, page.backLabel)
            Row(
                Modifier.align(Alignment.CenterStart).height(32.dp).clip(CircleShape)
                    .clickable(role = Role.Button, onClickLabel = backTo, onClick = back)
                    .semantics { contentDescription = backTo }
                    .padding(start = 4.dp, end = if (compact) 4.dp else 8.dp).testTag("bot_settings_back"),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                DirectionalIcon(MikaIcons.Back, null, Modifier.size(16.dp), tint = c.ink2)
                if (!compact) Text(page.backLabel, style = SettingsType.Button, color = c.ink2, maxLines = 1)
            }
            Text(
                title, Modifier.align(Alignment.Center).padding(horizontal = if (compact) 40.dp else 104.dp).semantics { heading() },
                style = SettingsType.Header, color = c.ink, maxLines = 1, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center,
            )
        }
        Row(Modifier.align(Alignment.CenterEnd), verticalAlignment = Alignment.CenterVertically) {
            right?.invoke(this)
            Box(
                Modifier.size(32.dp).clip(CircleShape).clickable(role = Role.Button, onClickLabel = closeLabel, onClick = page.onClose)
                    .semantics { contentDescription = closeLabel }.testTag("bot_settings_close"),
                contentAlignment = Alignment.Center,
            ) {
                Icon(MikaIcons.Close, null, Modifier.size(16.dp), tint = c.ink2)
            }
        }
    }
}

/**
 * A settings page inside the sheet ([PageScaffold], [SubPage]): the header, then the page's sections scrolling with 16 dp at the
 * sides and 48 below the last one.
 */
@Composable
fun SettingsSheetBody(
    title: String,
    onBack: () -> Unit,
    page: SettingsSheetPage,
    modifier: Modifier = Modifier,
    right: (@Composable RowScope.() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    Column(Modifier.fillMaxSize()) {
        SettingsSheetHeader(title, onBack, page, right)
        Column(
            modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState())
                .then(if (page.bottomInset) Modifier.navigationBarsPadding() else Modifier).imePadding()
                .padding(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 48.dp),
            content = content,
        )
    }
}

/** The settings switch: 32 x 20 track, 16 dp knob 2 dp in, 0.15 s; on = ink track with a page-coloured knob; off = 22 % ink. */
@Composable
fun SiteSwitch(
    checked: Boolean,
    onCheckedChange: ((Boolean) -> Unit)?,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    val c = MikaTheme.colors
    val knob by animateDpAsState(if (checked) 14.dp else 2.dp, if (MikaTheme.reduceMotion) tween(0) else tween(150), label = "site-switch")
    Box(
        modifier.sizeIn(minWidth = 48.dp, minHeight = 48.dp).alpha(if (enabled) 1f else .5f)
            .then(
                if (onCheckedChange != null) Modifier.toggleable(value = checked, enabled = enabled, role = Role.Switch, onValueChange = onCheckedChange)
                else Modifier,
            ),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.size(width = 32.dp, height = 20.dp).clip(CircleShape)
                .background(if (checked) c.ink else c.ink.fade(.22f))
                .then(if (checked) Modifier else Modifier.border(1.dp, c.ink.fade(if (c.isDark) .4f else .5f), CircleShape)),
        ) {
            Box(Modifier.offset(x = knob, y = 2.dp).size(16.dp).shadow(1.dp, CircleShape).background(if (checked) c.bg else Color.White, CircleShape))
        }
    }
}

/**
 * `.ui-button` in a settings row: 28 tall, fully round, 12 at the sides, 13/500. [primary]: ink with the page colour's text;
 * otherwise a 5 % ink fill; [quiet] (`.settings-quiet`): text only in the secondary ink.
 */
@Composable
fun SettingsPill(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    primary: Boolean = false,
    quiet: Boolean = false,
    enabled: Boolean = true,
    height: Dp = 28.dp,
    wrapLabel: Boolean = false,
) {
    val c = MikaTheme.colors
    val fg = when {
        primary -> c.bg
        quiet -> c.ink2
        else -> c.ink
    }
    Box(
        modifier.heightIn(min = height).clip(if (quiet) RoundedCornerShape(6.dp) else CircleShape)
            .background(
                when {
                    primary -> c.ink
                    quiet -> Color.Transparent
                    else -> c.ink.fade(.05f)
                },
            )
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .alpha(if (enabled) 1f else .5f)
            .padding(horizontal = if (quiet) 6.dp else 12.dp, vertical = if (quiet) 2.dp else 4.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(text, style = SettingsType.Button, color = fg, maxLines = if (wrapLabel) Int.MAX_VALUE else 1,
            overflow = if (wrapLabel) TextOverflow.Clip else TextOverflow.Ellipsis, textAlign = TextAlign.Center)
    }
}

/** The 6 dp status dot before a status line or value ("● 就緒"), 6 dp before the text. */
@Composable
fun StatusDot(color: Color, modifier: Modifier = Modifier) {
    Box(modifier.padding(end = 6.dp).size(6.dp).background(color, CircleShape))
}

/** A line with a leading status dot, in the settings type. */
@Composable
internal fun DotLine(text: String, dot: Color?, style: TextStyle, color: Color, modifier: Modifier = Modifier, maxLines: Int = Int.MAX_VALUE) {
    Row(modifier, verticalAlignment = Alignment.CenterVertically) {
        if (dot != null) StatusDot(dot)
        Text(text, style = style, color = color, maxLines = maxLines, overflow = TextOverflow.Ellipsis)
    }
}

/** The leading icon of a settings row: a 32 dp circle on 5 % ink, the icon 18 dp in the secondary ink. */
@Composable
internal fun SettingsIconCircle(icon: ImageVector, tint: Color = MikaTheme.colors.ink2) {
    Box(Modifier.size(32.dp).background(MikaTheme.colors.ink.fade(.05f), CircleShape), contentAlignment = Alignment.Center) {
        Icon(icon, null, Modifier.size(18.dp), tint = tint)
    }
}

/** A settings section's spacing: 24 between sections, 8 from a title to its card ([GroupLabel], [GroupCard], [FooterNote]). */
internal object SettingsSpace {
    val SectionTop = 16.dp
    val TitleToCard = 8.dp
    val AfterCard = 8.dp
}
