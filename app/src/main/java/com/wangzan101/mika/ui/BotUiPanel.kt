package com.wangzan101.mika.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.indication
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.wangzan101.mika.R
import com.wangzan101.mika.core.memory.MemoryStatus
import com.wangzan101.mika.memory.MemoryRuntime
import com.wangzan101.mika.settings.ProviderStore
import com.wangzan101.mika.ui.components.Adaptive
import com.wangzan101.mika.ui.components.PanelMode
import com.wangzan101.mika.ui.components.RowChevron
import com.wangzan101.mika.ui.theme.MikaIcons
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.theme.MikaType
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** The bot panel's tabs, named as on woowtechbot's site (owner 2026-11-29; the iOS app has the same three). */
internal enum class BotPanelTab(val label: Int, val tag: String) {
    Details(R.string.bot_ui_panel_details, "bot_panel_tab_details"),
    Library(R.string.bot_ui_panel_library, "bot_panel_tab_library"),
    Computer(R.string.bot_ui_panel_computer, "bot_panel_tab_computer"),
}

/** What the chat column needs from the bot panel: the header's name pill toggles it, and a docked panel narrows the chat. */
internal data class BotUiPanelHost(val open: Boolean, val docked: Boolean, val toggle: () -> Unit)

/** Provided by [BotUiHistoryHost] around the chat; null where the chat header is used on its own. */
internal val LocalBotUiPanel = compositionLocalOf<BotUiPanelHost?> { null }

/** Conversations listed before 更多. */
private const val PANEL_CONVERSATIONS = 5

private val PanelEasing = CubicBezierEasing(.22f, 1f, .36f, 1f)

/** The site's `panel-in`: the panel fades in while it slides 28 dp in from the end edge; nothing moves with reduced motion. */
@Composable
internal fun botUiPanelEnter(): EnterTransition {
    if (MikaTheme.reduceMotion) return EnterTransition.None
    val shift = with(LocalDensity.current) { 28.dp.roundToPx() }
    val fromEnd = if (LocalLayoutDirection.current == LayoutDirection.Rtl) -shift else shift
    return fadeIn(tween(220, easing = PanelEasing)) + slideInHorizontally(tween(220, easing = PanelEasing)) { fromEnd }
}

/** A panel over the chat fades out; a docked one goes at once, so the chat widens in the same frame as its margins change. */
@Composable
internal fun botUiPanelExit(mode: PanelMode): ExitTransition =
    if (MikaTheme.reduceMotion || mode == PanelMode.Docked) ExitTransition.None else fadeOut(tween(140, easing = PanelEasing))

/**
 * WOOWTECH fork (owner 2026-11-29): woowtechbot's bot panel, opened from the chat header's name pill. [mode] says where it is
 * ([Adaptive.panel]): docked at the end edge with a hairline, floating over the chat with a
 * shadow, or covering the chat; at the end edge it keeps clear of that edge's cutout or navigation bar itself.
 *
 * Top row ⚙ (settings) and ✕; the conversation's icon and name, which open the name and icon editor; then three tabs on a
 * segmented pill that stays at the top while the rest scrolls. Details: the model, the conversations (search, new chat, the
 * first five and 更多), the empty chat's suggestions (a tap sends one) and this conversation's find and files. Library: memory
 * and skills with their counts. Computer: this assistant runs on this phone or device, then website sign-ins and MCP servers.
 * [rows] are the inbox's rows in its order; [onShowChat] follows a switch, a new chat or a sent suggestion.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun BotUiPanel(
    vm: ChatViewModel,
    ui: ChatUi,
    mode: PanelMode,
    rows: List<BotUiHistoryRow>?,
    running: (String) -> Boolean,
    tab: BotPanelTab,
    onTab: (BotPanelTab) -> Unit,
    inboxDocked: Boolean,
    onClose: () -> Unit,
    onShowChat: () -> Unit,
    onOpenInbox: () -> Unit,
    onSettings: () -> Unit,
    onModels: () -> Unit,
    onMemory: () -> Unit,
    onSkills: () -> Unit,
    onWebLogins: () -> Unit,
    onMcpServers: () -> Unit,
    onFiles: (() -> Unit)?,
    onSuggestion: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val c = MikaTheme.colors
    val identity by rememberBotUiIdentity(vm, ui)
    val providers = remember(context) { ProviderStore.get(context) }
    val roles by providers.roles.collectAsState()
    val configs by providers.configs.collectAsState()
    val model = roles.main?.let { id -> configs.firstOrNull { it.id == id } }?.model
    // The memory store is read and decrypted on first use, so the counts load off the main thread once Library is shown.
    val library = tab == BotPanelTab.Library
    val memories by produceState<Int?>(null, library) {
        if (!library) return@produceState
        val store = withContext(Dispatchers.IO) { runCatching { MemoryRuntime.of(context).store() }.getOrNull() } ?: return@produceState
        store.items.collect { items -> value = items.count { it.status == MemoryStatus.active } }
    }
    val skills by produceState<Int?>(null, library) {
        if (library) value = withContext(Dispatchers.IO) { runCatching { MemoryRuntime.of(context).skills().list().size }.getOrNull() }
    }
    var editing by rememberSaveable { mutableStateOf<String?>(null) }
    var finding by rememberSaveable { mutableStateOf(false) }
    var files by rememberSaveable { mutableStateOf(false) }
    var searching by rememberSaveable { mutableStateOf(false) }
    var query by rememberSaveable { mutableStateOf("") }
    var expanded by rememberSaveable { mutableStateOf(false) }
    val searchLabel = stringResource(R.string.bot_ui_search_history)
    val editLabel = stringResource(R.string.bot_ui_profile)
    // Over the chat the panel closes on Back, as a page would; docked it is part of the layout like the docked inbox, so Back
    // stays with the chat (its menus, then leaving the app).
    BackHandler(enabled = mode != PanelMode.Docked, onBack = onClose)
    val hairline = c.ink.copy(alpha = .06f)
    Column(
        modifier
            .then(if (mode == PanelMode.Floating) Modifier.shadow(16.dp, RectangleShape, clip = false,
                ambientColor = Color.Black.copy(alpha = if (c.isDark) .5f else .12f),
                spotColor = Color.Black.copy(alpha = if (c.isDark) .7f else .2f)) else Modifier)
            .background(c.bg)
            // Beside or over the chat, a hairline at its start edge: half a dp of ink at 6 %, as on the site.
            .then(if (mode == PanelMode.FullScreen) Modifier else Modifier.drawBehind {
                val x = if (layoutDirection == LayoutDirection.Ltr) .25.dp.toPx() else size.width - .25.dp.toPx()
                drawLine(hairline, Offset(x, 0f), Offset(x, size.height), strokeWidth = .5.dp.toPx())
            })
            .windowInsetsPadding(if (mode == PanelMode.FullScreen) WindowInsets.safeDrawing
                else WindowInsets.safeDrawing.only(WindowInsetsSides.Vertical + WindowInsetsSides.End))
            // At the end edge the panel is 320 wide inside those insets, so it grows by them instead of the host reading them.
            .then(if (mode == PanelMode.FullScreen) Modifier else Modifier.width(Adaptive.PanelWidth))
            .testTag("bot_panel"),
    ) {
        // 50 dp, the buttons at the end 10 dp apart and 13 dp from the edge: 40 dp circles in 48 dp targets, hence the smaller numbers.
        Row(Modifier.fillMaxWidth().height(50.dp).padding(horizontal = 9.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp, Alignment.End)) {
            Box(Modifier.testTag("bot_panel_settings")) { BotUiRoundButton(MikaIcons.Gear, stringResource(R.string.settings_title), onClick = onSettings) }
            Box(Modifier.testTag("bot_panel_close")) { BotUiRoundButton(MikaIcons.Close, stringResource(R.string.bot_ui_close), onClick = onClose) }
        }
        val now = System.currentTimeMillis()
        val idle = ui.composer == ComposerMode.Idle && !ui.importing
        val matching = remember(rows, query) { botUiFilterHistory(rows.orEmpty(), query) }
        val shown = if (expanded) matching else matching.take(PANEL_CONVERSATIONS)
        LazyColumn(Modifier.weight(1f).fillMaxWidth().testTag("bot_panel_list"), contentPadding = PaddingValues(bottom = 24.dp)) {
            item("identity") {
                Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 2.dp, bottom = 6.dp),
                    horizontalAlignment = Alignment.CenterHorizontally) {
                    // The 64 dp icon in a rounded 18 dp target; it and the name open the name and icon editor.
                    Box(Modifier.size(64.dp).clip(RoundedCornerShape(18.dp))
                        .clickable(onClickLabel = editLabel, role = Role.Button) { editing = vm.botUiConversationId() }
                        .testTag("bot_panel_avatar")) {
                        BotUiAvatar(identity.second, Modifier.fillMaxSize())
                    }
                    Box(Modifier.heightIn(min = 48.dp).clip(RoundedCornerShape(12.dp))
                        .clickable(onClickLabel = editLabel, role = Role.Button) { editing = vm.botUiConversationId() }
                        .padding(horizontal = 12.dp).testTag("bot_panel_name"), contentAlignment = Alignment.Center) {
                        Text(identity.first, color = c.ink, fontSize = 17.sp, lineHeight = 24.sp, fontWeight = FontWeight.SemiBold,
                            textAlign = TextAlign.Center, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                    Text(stringResource(R.string.bot_ui_local_assistant), color = c.ink2, fontSize = 13.sp, lineHeight = 16.sp)
                }
            }
            stickyHeader("tabs") {
                // A 26 dp segmented pill: the track at 5 % ink, the chosen tab at 10 % and bold. Each tab takes the touch over the
                // whole 48 dp row and shows the press on its part of the pill.
                Box(Modifier.fillMaxWidth().background(c.bg).padding(horizontal = 16.dp).height(48.dp), contentAlignment = Alignment.Center) {
                    Box(Modifier.fillMaxWidth().height(26.dp).clip(CircleShape).background(c.ink.copy(alpha = .05f)))
                    Row(Modifier.fillMaxWidth().fillMaxHeight().selectableGroup()) {
                        BotPanelTab.entries.forEach { t ->
                            val chosen = t == tab
                            val press = remember { MutableInteractionSource() }
                            Box(Modifier.weight(1f).fillMaxHeight()
                                .selectable(selected = chosen, interactionSource = press, indication = null, role = Role.Tab) { onTab(t) }
                                .testTag(t.tag), contentAlignment = Alignment.Center) {
                                Box(Modifier.fillMaxWidth().height(26.dp).clip(CircleShape)
                                    .background(if (chosen) c.ink.copy(alpha = .10f) else Color.Transparent)
                                    .indication(press, LocalIndication.current), contentAlignment = Alignment.Center) {
                                    Text(stringResource(t.label), color = if (chosen) c.ink else c.ink2, fontSize = 13.sp, lineHeight = 16.sp,
                                        fontWeight = if (chosen) FontWeight.SemiBold else FontWeight.Normal, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                }
                            }
                        }
                    }
                }
            }
            when (tab) {
                BotPanelTab.Details -> {
                    item("model") {
                        BotUiCard(Modifier.padding(start = 12.dp, end = 12.dp, top = 8.dp)) {
                            PanelRow(MikaIcons.Spark, stringResource(R.string.settings_model), "bot_panel_model",
                                value = model ?: stringResource(R.string.settings_not_set), onClick = onModels)
                        }
                    }
                    item("conversations") {
                        Row(Modifier.fillMaxWidth().padding(end = 6.dp), verticalAlignment = Alignment.Bottom) {
                            PanelHeading(stringResource(R.string.bot_ui_panel_conversations), Modifier.weight(1f))
                            Box(Modifier.size(48.dp).clip(CircleShape)
                                .clickable(role = Role.Button) { searching = !searching; if (!searching) query = "" }
                                .semantics { contentDescription = searchLabel }.testTag("bot_panel_search"), contentAlignment = Alignment.Center) {
                                Icon(MikaIcons.Search, null, Modifier.size(18.dp), tint = if (searching) c.ink else c.ink2)
                            }
                        }
                    }
                    if (searching) item("search") {
                        BotUiSearchPill(query, { query = it }, searchLabel, Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
                            testTag = "bot_panel_search_field")
                    }
                    if (!vm.canSwitch()) item("busy") {
                        Text(stringResource(R.string.drawer_busy), Modifier.padding(horizontal = 20.dp, vertical = 4.dp), color = c.ink3, style = MikaType.Hint)
                    }
                    item("new") {
                        PanelRow(MikaIcons.New, stringResource(R.string.chat_new), "bot_panel_new",
                            Modifier.padding(horizontal = 8.dp).clip(RoundedCornerShape(14.dp)), enabled = vm.canSwitch(), chevron = false) {
                            vm.newConversation(); onShowChat()
                        }
                    }
                    when {
                        rows == null -> item("loading") {
                            Text(stringResource(R.string.bot_ui_loading), Modifier.padding(horizontal = 20.dp, vertical = 12.dp), color = c.ink3)
                        }
                        matching.isEmpty() && query.isNotBlank() -> item("no-results") {
                            Text(stringResource(R.string.bot_ui_no_results), Modifier.padding(horizontal = 20.dp, vertical = 12.dp), color = c.ink3)
                        }
                    }
                    items(shown, key = { "conversation-" + it.summary.id }) { row ->
                        val selected = row.summary.id == ui.conversationId
                        val busy = running(row.summary.id)
                        PanelConversation(row, selected, busy, enabled = selected || vm.canSwitch(), now = now) {
                            if (!selected) { if (busy) vm.switchTo(row.summary.id) else vm.openConversation(row.summary.id) }
                            onShowChat()
                        }
                    }
                    if (matching.size > shown.size) item("more") {
                        // With the inbox beside the chat the rest shows here; otherwise 更多 is the inbox page.
                        PanelRow(MikaIcons.More, stringResource(R.string.bot_ui_panel_more), "bot_panel_more",
                            Modifier.padding(horizontal = 8.dp).clip(RoundedCornerShape(14.dp)), chevron = !inboxDocked) {
                            if (inboxDocked) { expanded = true } else onOpenInbox()
                        }
                    }
                    item("try") { PanelHeading(stringResource(R.string.bot_ui_panel_try)) }
                    item("suggestions") {
                        // The empty chat's examples; a tap sends one at once (not while a task here runs or waits for an answer).
                        BotUiCard(Modifier.padding(horizontal = 12.dp)) {
                            ChatCopy.examples.forEachIndexed { i, example ->
                                if (i > 0) BotUiCardDivider()
                                PanelRow(exampleIcon(example.kind), example.text, "bot_panel_suggestion_$i", enabled = idle, chevron = false,
                                    maxLines = 2) { onSuggestion(example.text) }
                            }
                        }
                    }
                    item("this") { PanelHeading(stringResource(R.string.bot_ui_panel_this_chat)) }
                    item("this-rows") {
                        BotUiCard(Modifier.padding(horizontal = 12.dp)) {
                            PanelRow(MikaIcons.Search, stringResource(R.string.bot_ui_find), "bot_panel_find") { finding = true }
                            BotUiCardDivider()
                            PanelRow(MikaIcons.Doc, stringResource(R.string.bot_ui_files), "bot_panel_files") {
                                if (onFiles != null) onFiles() else { files = true }
                            }
                        }
                    }
                }
                BotPanelTab.Library -> item("library") {
                    BotUiCard(Modifier.padding(start = 12.dp, end = 12.dp, top = 8.dp)) {
                        PanelRow(MikaIcons.Heart, stringResource(R.string.memory_memory), "bot_panel_memory", value = memories?.toString(),
                            onClick = onMemory)
                        BotUiCardDivider()
                        PanelRow(MikaIcons.Book, stringResource(R.string.memory_skills), "bot_panel_skills", value = skills?.toString(),
                            onClick = onSkills)
                    }
                }
                BotPanelTab.Computer -> {
                    item("computer-note") {
                        Text(stringResource(R.string.bot_ui_panel_computer_note), Modifier.padding(start = 20.dp, end = 20.dp, top = 12.dp, bottom = 10.dp),
                            color = c.ink2, fontSize = 14.sp, lineHeight = 20.sp)
                    }
                    item("computer") {
                        BotUiCard(Modifier.padding(horizontal = 12.dp)) {
                            PanelRow(MikaIcons.Globe, stringResource(R.string.settings_web_logins), "bot_panel_web_logins", onClick = onWebLogins)
                            BotUiCardDivider()
                            PanelRow(MikaIcons.Link, stringResource(R.string.mcp_servers_title), "bot_panel_mcp", onClick = onMcpServers)
                        }
                    }
                }
            }
        }
    }
    editing?.let { id -> BotUiProfileEditor(vm.botUiStore, id, identity.first) { editing = null } }
    if (finding) BotUiFind(ui.exchanges) { finding = false }
    if (files) BotUiFiles(ui.exchanges.flatMap { it.files }) { files = false }
}

/** A section title: 13 sp / 600 in the secondary ink, a heading for screen readers. */
@Composable
private fun PanelHeading(text: String, modifier: Modifier = Modifier) {
    Text(text, modifier.padding(start = 20.dp, end = 20.dp, top = 18.dp, bottom = 6.dp).semantics { heading() },
        color = MikaTheme.colors.ink2, fontSize = 13.sp, lineHeight = 18.sp, fontWeight = FontWeight.SemiBold)
}

/** A row of the panel: at least 48 dp, a 20 dp icon, the title, an optional value and a chevron; the whole row is the target. */
@Composable
private fun PanelRow(
    icon: ImageVector,
    title: String,
    tag: String,
    modifier: Modifier = Modifier,
    value: String? = null,
    enabled: Boolean = true,
    chevron: Boolean = true,
    maxLines: Int = 1,
    onClick: () -> Unit,
) {
    val c = MikaTheme.colors
    Row(
        modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .alpha(if (enabled) 1f else .5f).padding(horizontal = 14.dp, vertical = 10.dp).testTag(tag),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Icon(icon, null, Modifier.size(20.dp), tint = c.ink2)
        Text(title, Modifier.weight(1f), color = c.ink, fontSize = 15.sp, lineHeight = 20.sp, maxLines = maxLines, overflow = TextOverflow.Ellipsis)
        if (value != null) Text(value, Modifier.widthIn(max = 150.dp), color = c.ink2, fontSize = 14.sp, lineHeight = 20.sp,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (chevron) RowChevron()
    }
}

/** A conversation as in the inbox, smaller: the 28 dp icon, the title (or that it is running) and the time; the current one shaded. */
@Composable
private fun PanelConversation(row: BotUiHistoryRow, selected: Boolean, running: Boolean, enabled: Boolean, now: Long, onClick: () -> Unit) {
    val c = MikaTheme.colors
    Row(
        Modifier.padding(horizontal = 8.dp).fillMaxWidth().heightIn(min = 48.dp).clip(RoundedCornerShape(14.dp))
            .background(if (selected) c.fill else Color.Transparent).clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 6.dp).testTag("bot_panel_conversation"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        BotUiAvatar(row.profile, Modifier.size(28.dp))
        Column(Modifier.weight(1f)) {
            Text(ChatCopy.plainTitle(row.summary.title), color = if (enabled) c.ink else c.ink3, fontSize = 14.sp, lineHeight = 19.sp,
                fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (running) Text(stringResource(R.string.drawer_running), color = c.accent, fontSize = 12.sp, lineHeight = 16.sp, maxLines = 1)
        }
        Text(conversationTime(row.summary.updatedAt, now), color = c.ink3, fontSize = 12.sp, lineHeight = 16.sp, maxLines = 1,
            style = TextStyle(fontFeatureSettings = "tnum"))
    }
}
