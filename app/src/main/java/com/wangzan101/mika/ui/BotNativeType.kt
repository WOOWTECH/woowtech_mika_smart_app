package com.wangzan101.mika.ui

import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.LinearGradientShader
import androidx.compose.ui.graphics.Shader
import androidx.compose.ui.graphics.ShaderBrush
import androidx.compose.ui.layout.layout
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** Chat type shared by the native service connection screens. */
internal object BotUiType {
    val Message = TextStyle(
        fontSize = 15.sp,
        lineHeight = 26.25.sp,
        lineHeightStyle = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None),
    )
    val Title15 = TextStyle(fontSize = 15.sp, lineHeight = 22.sp, fontWeight = FontWeight.Medium)
    val Body14 = TextStyle(fontSize = 14.sp, lineHeight = 21.sp)
    val Body13 = TextStyle(fontSize = 13.sp, lineHeight = 18.sp)
    val Medium13 = TextStyle(fontSize = 13.sp, lineHeight = 18.sp, fontWeight = FontWeight.Medium)
    val Small12 = TextStyle(fontSize = 12.sp, lineHeight = 16.sp)
    val Medium12 = TextStyle(fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Medium)
    val Mono12 = TextStyle(fontSize = 12.sp, lineHeight = 16.sp, fontFamily = FontFamily.Monospace)
}

/** Match the website's top-right to bottom-left bubble gradient. */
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

internal fun Modifier.hugAtMost(fraction: Float = .8f, max: Dp = 560.dp): Modifier = layout { measurable, constraints ->
    val limit = minOf(if (constraints.hasBoundedWidth) (constraints.maxWidth * fraction).toInt() else Int.MAX_VALUE, max.roundToPx())
    val placeable = measurable.measure(constraints.copy(minWidth = 0, maxWidth = limit.coerceAtLeast(0)))
    layout(placeable.width, placeable.height) { placeable.placeRelative(0, 0) }
}
