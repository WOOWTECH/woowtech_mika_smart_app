// WOOWTECH fork: settings as woowtechbot's settings sheet (owner 2026-11-29, chat-settings-alignment-spec §3).
// Not part of upstream Mika; see docs-woowtech/FORK.md.
package com.wangzan101.mika.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.MutableTransitionState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import com.wangzan101.mika.ui.components.Adaptive
import com.wangzan101.mika.ui.components.LocalSettingsLook
import com.wangzan101.mika.ui.components.LocalSettingsSheetPage
import com.wangzan101.mika.ui.components.SettingsSheetPage
import com.wangzan101.mika.ui.components.fade
import com.wangzan101.mika.ui.components.windowWidth
import com.wangzan101.mika.ui.theme.LocalMikaColors
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.theme.WoowSheetDarkColors
import com.wangzan101.mika.ui.theme.WoowSheetLightColors

private val PopEasing = CubicBezierEasing(.22f, 1f, .36f, 1f)

/**
 * woowtechbot's settings sheet (`SettingsModal`, measured from its phone layout): over the page it was opened from, 12 below the
 * status bar to the bottom, 16 dp top corners, a 1 px edge of 12 % ink on the settings palette, a 32 x 4 handle 8 from the top
 * (15 % ink), the 55 % / 18 % scrim; it enters with the site's 0.2 s `pop-in` (fade, scale .96, a 6 px rise). From
 * [Adaptive.SheetWindowMin] wide it is a centred window [Adaptive.SheetWindow] wide, without the handle. The pages inside draw
 * their own header ([com.wangzan101.mika.ui.components.SettingsSheetHeader]) and the settings parts
 * ([LocalSettingsLook]); ✕, the scrim, dragging the header down and Back on the first page close it, after the exit motion,
 * through [onDismissed]. [canPop]: Back goes to the page under this one ([onPop]) instead of closing.
 */
@Composable
internal fun BotUiSettingsSheet(
    backLabel: String,
    canPop: Boolean,
    onPop: () -> Unit,
    onDismissed: () -> Unit,
    onBeforeDismiss: () -> Unit = {},
    content: @Composable () -> Unit,
) {
    val colors = if (MikaTheme.colors.isDark) WoowSheetDarkColors else WoowSheetLightColors
    val visible = remember { MutableTransitionState(false).apply { targetState = true } }
    var closing by remember { mutableStateOf(false) }
    val beforeDismiss by androidx.compose.runtime.rememberUpdatedState(onBeforeDismiss)
    val dismiss: () -> Unit = remember { { if (!closing) { beforeDismiss(); closing = true; visible.targetState = false } } }
    LaunchedEffect(closing, visible.currentState, visible.isIdle) { if (closing && visible.isIdle && !visible.currentState) onDismissed() }
    BackHandler { if (canPop) onPop() else dismiss() }
    val reduce = MikaTheme.reduceMotion
    val rise = with(LocalDensity.current) { 6.dp.roundToPx() }
    val wide = Adaptive.sheetWindow(windowWidth())
    val windowHeight = LocalConfiguration.current.screenHeightDp.dp
    val shape = if (wide) RoundedCornerShape(16.dp) else RoundedCornerShape(topStart = 16.dp, topEnd = 16.dp)
    var drag by remember { mutableFloatStateOf(0f) }
    val dragDown = remember(wide) {
        if (wide) Modifier else Modifier.pointerInput(Unit) {
            detectVerticalDragGestures(onDragEnd = { drag = 0f }, onDragCancel = { drag = 0f }) { _, dy ->
                drag += dy
                if (drag > 140f) { drag = 0f; dismiss() }
            }
        }
    }
    val page = remember(backLabel, wide) {
        SettingsSheetPage(root = false, backLabel = backLabel, onClose = dismiss, bottomInset = !wide, drag = dragDown)
    }
    CompositionLocalProvider(LocalMikaColors provides colors, LocalSettingsLook provides true, LocalSettingsSheetPage provides page) {
        Box(Modifier.fillMaxSize()) {
            AnimatedVisibility(
                visibleState = visible,
                enter = if (reduce) EnterTransition.None else fadeIn(tween(200)),
                exit = if (reduce) ExitTransition.None else fadeOut(tween(200)),
            ) {
                Box(
                    Modifier.fillMaxSize().background(Color.Black.copy(alpha = if (colors.isDark) .55f else .18f))
                        .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null, onClick = dismiss),
                )
            }
            AnimatedVisibility(
                visibleState = visible,
                modifier = Modifier.align(if (wide) Alignment.Center else Alignment.BottomCenter),
                enter = if (reduce) EnterTransition.None else fadeIn(tween(200, easing = PopEasing)) +
                    scaleIn(tween(200, easing = PopEasing), initialScale = .96f) + slideInVertically(tween(200, easing = PopEasing)) { rise },
                exit = if (reduce) ExitTransition.None else fadeOut(tween(200, easing = PopEasing)) +
                    scaleOut(tween(200, easing = PopEasing), targetScale = .96f) + slideOutVertically(tween(200, easing = PopEasing)) { rise },
            ) {
                Box(
                    (if (wide) Modifier.width(Adaptive.SheetWindow).height(minOf(windowHeight * .86f, 760.dp))
                    else Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.statusBars).padding(top = 12.dp))
                        .clip(shape).background(colors.bg).border(1.dp, colors.ink.fade(.12f), shape)
                        // Taps on the sheet must not reach the scrim behind it.
                        .pointerInput(Unit) { detectTapGestures { } }
                        .testTag("bot_settings_sheet"),
                ) {
                    content()
                    if (!wide) Box(
                        Modifier.align(Alignment.TopCenter).padding(top = 8.dp).size(width = 32.dp, height = 4.dp).clip(RoundedCornerShape(2.dp))
                            .background(colors.ink.fade(.15f)),
                    )
                }
            }
        }
    }
}
