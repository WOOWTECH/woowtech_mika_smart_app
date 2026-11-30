package com.wangzan101.mika.ui

import com.wangzan101.mika.R
import com.wangzan101.mika.i18n.tr
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.ui.Alignment
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.Role
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.UriHandler
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import com.wangzan101.mika.ui.theme.MikaTheme

/** 按 Markdown 显示一段回答；流式草稿用临时闭合的语法预览。 */
@Composable
fun MarkdownText(markdown: String, style: TextStyle, modifier: Modifier = Modifier, streaming: Boolean = false) {
    // 流式片段更新频繁，在后台解析；上一帧保留到新片段准备好，避免主线程卡顿和文字闪空。
    val colors = MikaTheme.colors
    // WOOWTECH fork (owner 2026-11-29, spec §2.5): woowtechbot's Markdown in the woowtech build.
    val site = botUiEnabled(LocalContext.current)
    val styles = remember(colors, site) { if (site) MarkdownModel.Styles.site(colors) else MarkdownModel.Styles.of(colors) }
    val blocks = if (streaming) {
        val parsed by produceState<List<MdBlock>>(emptyList(), markdown, styles) {
            value = withContext(Dispatchers.Default) { MarkdownModel.parseStreaming(markdown, styles) }
        }
        parsed
    } else remember(markdown, styles) { MarkdownModel.parse(markdown, styles) }
    val context = LocalContext.current
    val uriHandler = remember(context) {
        object : UriHandler {
            override fun openUri(uri: String) {
                try {
                    context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(uri)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                } catch (e: ActivityNotFoundException) {
                    Toast.makeText(context, tr(R.string.no_app_for_link), Toast.LENGTH_SHORT).show()
                }
            }
        }
    }
    CompositionLocalProvider(LocalUriHandler provides uriHandler) {
        Blocks(blocks, style, modifier, depth = 0, site = site)
    }
}

@Composable
private fun Blocks(blocks: List<MdBlock>, style: TextStyle, modifier: Modifier = Modifier, depth: Int, gap: Int = 8, site: Boolean = false) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(gap.dp)) {
        blocks.forEachIndexed { i, b -> if (site) SiteBlock(b, style, depth, first = i == 0) else Block(b, style, depth) }
    }
}

/**
 * WOOWTECH fork (spec §2.5): a block as woowtechbot draws it. Paragraphs 8 apart; h1 20/26, h2 17/24, h3 and h4 15, all 600,
 * h1 12 below what precedes it; lists 20 in with items 4 apart; quotes behind a 2 dp hairline 12 in, secondary ink; code blocks
 * on the inset colour with a 40 % hairline, 12 / 8 corners and a header with the language and 複製, 13/20 at 12 x 8; tables with
 * 600 headers and 40 % hairlines under the rows; rules as a 40 % hairline.
 */
@Composable
private fun SiteBlock(b: MdBlock, style: TextStyle, depth: Int, first: Boolean) {
    val c = MikaTheme.colors
    val line = c.hair.copy(alpha = c.hair.alpha * .4f)
    when (b) {
        is MdBlock.Para -> Text(b.text, style = style)
        is MdBlock.Heading -> Text(
            b.text,
            Modifier.padding(top = if (b.level == 1 && !first) 4.dp else 0.dp),
            style = style.copy(
                fontSize = when (b.level) { 1 -> 20.sp; 2 -> 17.sp; else -> 15.sp },
                lineHeight = when (b.level) { 1 -> 26.sp; 2 -> 24.sp; else -> style.lineHeight },
                fontWeight = FontWeight.SemiBold,
            ),
        )
        is MdBlock.Code -> {
            val shape = RoundedCornerShape(if (c.isDark) 12.dp else 8.dp)
            val context = LocalContext.current
            val small = style.copy(fontSize = 12.sp, lineHeight = 16.sp, color = c.ink2)
            Column(Modifier.fillMaxWidth().clip(shape).background(c.inset).border(1.dp, line, shape)) {
                Row(Modifier.fillMaxWidth().padding(start = 12.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(b.info.substringBefore(' '), Modifier.weight(1f), style = small, maxLines = 1)
                    Text(
                        stringResource(R.string.chat_copy),
                        Modifier.clip(RoundedCornerShape(6.dp)).clickable(role = Role.Button) { copyMessage(context, b.code) }
                            .padding(horizontal = 8.dp, vertical = 6.dp),
                        style = small,
                    )
                }
                Box(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 8.dp)) {
                    Text(b.code, style = style.copy(fontFamily = FontFamily.Monospace, fontSize = 13.sp, lineHeight = 20.sp), softWrap = false)
                }
            }
        }
        is MdBlock.Quote -> Row(Modifier.height(IntrinsicSize.Min)) {
            Box(Modifier.width(2.dp).fillMaxHeight().background(c.hair))
            Blocks(b.blocks, style.copy(color = c.ink2), Modifier.padding(start = 12.dp), depth + 1, site = true)
        }
        is MdBlock.ListBlock -> Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            b.items.forEachIndexed { i, item ->
                Row {
                    val marker = if (b.start != null) "${b.start + i}." else if (depth % 2 == 0) "•" else "◦"
                    Text(marker, Modifier.width(20.dp), style = style.copy(color = c.ink2))
                    Blocks(item, style, depth = depth + 1, gap = if (b.tight) 4 else 8, site = true)
                }
            }
        }
        is MdBlock.Table -> TableBlock(b, style, site = true)
        MdBlock.Rule -> Box(Modifier.fillMaxWidth().padding(vertical = 4.dp).height(1.dp).background(line))
    }
}

@Composable
private fun Block(b: MdBlock, style: TextStyle, depth: Int) {
    when (b) {
        is MdBlock.Para -> Text(b.text, style = style)
        is MdBlock.Heading -> Text(
            b.text,
            Modifier.padding(top = 2.dp),
            style = style.copy(
                fontSize = when (b.level) { 1 -> 19.sp; 2 -> 17.5.sp; 3 -> 16.sp; else -> style.fontSize },
                lineHeight = when (b.level) { 1 -> 25.sp; 2 -> 23.sp; else -> style.lineHeight },
                fontWeight = FontWeight.SemiBold,
            ),
        )
        is MdBlock.Code -> Box(
            Modifier.fillMaxWidth().background(MikaTheme.colors.fill, RoundedCornerShape(10.dp))
                .horizontalScroll(rememberScrollState()).padding(horizontal = 11.dp, vertical = 9.dp),
        ) {
            Text(b.code, style = style.copy(fontFamily = FontFamily.Monospace, fontSize = 13.sp, lineHeight = 19.sp), softWrap = false)
        }
        is MdBlock.Quote -> Row(Modifier.height(IntrinsicSize.Min)) {
            Box(Modifier.width(3.dp).fillMaxHeight().background(MikaTheme.colors.hair, RoundedCornerShape(2.dp)))
            Blocks(b.blocks, style.copy(color = MikaTheme.colors.ink2), Modifier.padding(start = 10.dp), depth + 1)
        }
        is MdBlock.ListBlock -> Column(verticalArrangement = Arrangement.spacedBy(if (b.tight) 3.dp else 8.dp)) {
            b.items.forEachIndexed { i, item ->
                Row {
                    val marker = if (b.start != null) "${b.start + i}." else if (depth % 2 == 0) "•" else "◦"
                    Text(marker, Modifier.widthIn(min = 18.dp).padding(end = 6.dp), style = style.copy(color = MikaTheme.colors.ink2))
                    Blocks(item, style, depth = depth + 1, gap = if (b.tight) 3 else 8)
                }
            }
        }
        is MdBlock.Table -> TableBlock(b, style)
        MdBlock.Rule -> Box(Modifier.fillMaxWidth().padding(vertical = 4.dp).height(0.5.dp).background(MikaTheme.colors.hair))
    }
}

/** 表格:各列取本列最宽的格(有上限,超了换行),各行取本行最高的格;整张表可左右滑动。 */
@Composable
private fun TableBlock(t: MdBlock.Table, style: TextStyle, site: Boolean = false) {
    val cols = t.header.size
    if (cols == 0) return
    // WOOWTECH fork (spec §2.5): woowtechbot's tables: 600 headers, 8 x 6 cells, a 40 % hairline under each row, no grid.
    val line = MikaTheme.colors.hair.copy(alpha = MikaTheme.colors.hair.alpha * .4f)
    val cellStyle = style.copy(fontSize = 13.5.sp, lineHeight = 19.sp)
    val rows = listOf(t.header) + t.rows
    val scroll = rememberScrollState()
    Column {
        Box(Modifier.horizontalScroll(scroll)) {
            Layout(
                content = {
                    rows.forEachIndexed { r, row ->
                        row.forEach { cell ->
                            Box(
                                if (site) {
                                    Modifier.drawBehind {
                                        drawLine(line, Offset(0f, size.height - 0.5.dp.toPx()), Offset(size.width, size.height - 0.5.dp.toPx()), 1.dp.toPx())
                                    }.padding(horizontal = 8.dp, vertical = 6.dp)
                                } else Modifier.border(0.5.dp, MikaTheme.colors.hair)
                                    .then(if (r == 0) Modifier.background(MikaTheme.colors.fill) else Modifier)
                                    .padding(horizontal = 9.dp, vertical = 6.dp),
                            ) {
                                Text(cell, style = if (r == 0) cellStyle.copy(fontWeight = FontWeight.SemiBold) else cellStyle)
                            }
                        }
                    }
                },
                modifier = if (site) Modifier else Modifier.border(0.5.dp, MikaTheme.colors.hair, RoundedCornerShape(2.dp)),
            ) { measurables, _ ->
                val maxCol = 240.dp.roundToPx()
                val minCol = 48.dp.roundToPx()
                val widths = IntArray(cols)
                measurables.forEachIndexed { i, m ->
                    val c = i % cols
                    widths[c] = maxOf(widths[c], m.maxIntrinsicWidth(Constraints.Infinity).coerceIn(minCol, maxCol))
                }
                val heights = measurables.chunked(cols).map { row -> row.withIndex().maxOf { (c, m) -> m.minIntrinsicHeight(widths[c]) } }
                // 同一行的格一样高,边框和表头底色才对齐
                val placeables = measurables.mapIndexed { i, m -> m.measure(Constraints.fixed(widths[i % cols], heights[i / cols])) }
                layout(widths.sum(), heights.sum()) {
                    var y = 0
                    placeables.chunked(cols).forEachIndexed { r, row ->
                        var x = 0
                        row.forEachIndexed { c, p ->
                            p.place(x, y)
                            x += widths[c]
                        }
                        y += heights[r]
                    }
                }
            }
        }
        if (scroll.canScrollForward || scroll.canScrollBackward) {
            Text(
                stringResource(R.string.markdown_table_scroll_hint),
                modifier = Modifier.padding(top = 4.dp),
                style = style.copy(fontSize = 12.sp, color = MikaTheme.colors.ink2),
            )
        }
    }
}
