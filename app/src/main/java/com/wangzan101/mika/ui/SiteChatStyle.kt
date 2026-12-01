package com.wangzan101.mika.ui

import androidx.compose.runtime.compositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathOperation
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.addOutline
import androidx.compose.ui.unit.dp
import com.wangzan101.mika.chat.BotUiProfile

/** Present only within the local conversation, never the separate native bot or Apporo UI. */
internal val LocalSiteChatProfile = compositionLocalOf<BotUiProfile?> { null }

internal fun siteBubbleRadius(dark: Boolean) = if (dark) 22.dp else 16.dp

/** The one-pixel highlight follows the same rounded outline as the bubble. */
internal fun Modifier.topHighlight(shape: Shape, color: Color): Modifier = drawWithCache {
    val outer = Path().apply { addOutline(shape.createOutline(size, layoutDirection, this@drawWithCache)) }
    val lower = Path().apply {
        addOutline(shape.createOutline(size, layoutDirection, this@drawWithCache))
        translate(Offset(0f, 1.dp.toPx()))
    }
    val band = Path().apply { op(outer, lower, PathOperation.Difference) }
    onDrawWithContent { drawContent(); drawPath(band, color) }
}
