package com.wangzan101.mika.ui

import androidx.compose.foundation.gestures.scrollBy
import com.wangzan101.mika.core.agent.QuoteMessage
import com.wangzan101.mika.core.record.ConversationTokens
import com.wangzan101.mika.core.cap.web.AttachedPage
import com.wangzan101.mika.ui.components.DirectionalIcon
import com.wangzan101.mika.ui.components.keepsKeyboard
import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.annotation.StringRes
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.LocalTextSelectionColors
import androidx.compose.foundation.text.selection.TextSelectionColors
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.wangzan101.mika.R
import com.wangzan101.mika.cap.web.KeptPage
import com.wangzan101.mika.chat.SharedFile
import com.wangzan101.mika.confirm.ConfirmationCopy
import com.wangzan101.mika.settings.Prerequisites
import com.wangzan101.mika.takeover.Takeover
import com.wangzan101.mika.task.SteerNote
import com.wangzan101.mika.task.SteerState
import com.wangzan101.mika.task.TaskService
import com.wangzan101.mika.task.unconsumed
import com.wangzan101.mika.ui.components.BarIconButton
import com.wangzan101.mika.ui.components.ButtonKind
import com.wangzan101.mika.ui.components.ButtonSize
import com.wangzan101.mika.ui.components.GlassBackdrop
import com.wangzan101.mika.ui.components.GlassBar
import com.wangzan101.mika.ui.components.MikaButton
import com.wangzan101.mika.ui.components.MikaCard
import com.wangzan101.mika.ui.components.PageBackground
import com.wangzan101.mika.ui.components.TopBar
import com.wangzan101.mika.ui.components.cardSurface
import com.wangzan101.mika.ui.components.floatShadow
import com.wangzan101.mika.ui.components.glassSource
import com.wangzan101.mika.ui.components.rememberGlassBackdrop
import com.wangzan101.mika.ui.theme.MikaIcons
import com.wangzan101.mika.ui.theme.MikaMotion
import com.wangzan101.mika.ui.theme.MikaShapes
import com.wangzan101.mika.ui.theme.MikaSize
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.viewer.FileViewer
import com.wangzan101.mika.ui.theme.MikaType
import com.wangzan101.mika.voice.HoldToTalk
import com.wangzan101.mika.voice.VoiceSource
import kotlinx.coroutines.delay
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.time.LocalTime
import com.wangzan101.mika.ui.components.Adaptive
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.draw.drawWithContent
import java.time.ZoneId
import com.wangzan101.mika.ui.components.fade
import com.wangzan101.mika.core.userscreen.UserScreenMessage
import com.wangzan101.mika.ui.components.windowWidth

/**
 * 对话页:顶栏(左边打开侧栏、中间对话标题和此刻在做什么、右边新对话),对话在顶栏和玻璃输入栏之间滚动。
 * 进行中是一行状态加一条竖线步骤,不套卡片;要你处理时停在当前步,下面一张白卡;完成后过程收成一行,回答直接排在背景上。
 * Agent 的虚拟屏以悬浮小窗([AgentPip])盖在对话上,不占布局。
 */
@Composable
fun ChatScreen(
    vm: ChatViewModel,
    check: Prerequisites.Check,
    frames: StateFlow<Bitmap?>,
    webOpen: StateFlow<Boolean>,
    reduceMotion: Boolean,
    /** 左上角菜单:打开侧栏。 */
    onOpenDrawer: () -> Unit,
    /** 被拦下的提示里的「去设置」。 */
    openSettings: () -> Unit,
    openRun: (String) -> Unit = {},
    /** 任务要用手机而手机操作没准备好:最后一轮下面放一行去设置。 */
    phoneSetupNeeded: Boolean = false,
    openPhoneSetup: () -> Unit = {},
    /** 按运行记录取依据的来处(「来源」胶囊和点开后的截图);读盘的活由调用方放到后台线程。 */
    loadSource: suspend (runId: String) -> EvidenceSource? = { null },
    openSource: (runId: String?, legacyText: String?) -> Unit = { _, _ -> },
    /** 输入栏按住说话从这里开会话;null 时只能打字。 */
    voice: VoiceSource? = null,
    /** 「还不能语音输入」里的「去选」。 */
    openSpeechModel: () -> Unit = {},
    /** Optional direct model destination for the WOOWTECH composer panel. */
    onBotModels: () -> Unit = openSettings,
    /**
     * WOOWTECH fork (model onboarding 12/27): 「连接 AI」(缺 AI 时被拦下的卡片、输入列上方的小卡)。
     * 为 null 是这个品牌没有「连接 AI」流程(Apporo、上游):卡片照旧「去设置」,也不显示小卡。
     */
    openConnect: (() -> Unit)? = null,
    /** WOOWTECH fork (model onboarding 12/27): 选过「稍后设定」又还没连 AI:输入列上方放一张小卡(见 [ConnectFlow.showNudge])。 */
    connectNudge: Boolean = false,
) {
    val ui by vm.ui.collectAsState()
    val others by vm.otherRunning.collectAsState()
    val keptAny by vm.keptPage.collectAsState()
    // 只管这个对话留下的那一页
    val kept = keptAny?.takeIf { it.conversationId == ui.conversationId }
    val live by frames.collectAsState()
    val webLive by webOpen.collectAsState()
    // 任务一结束虚拟屏就释放了;完成时小窗还要停留几秒打勾,继续显示最后一帧
    var lastFrame by remember { mutableStateOf<Bitmap?>(null) }
    var lastFrameWasWeb by remember { mutableStateOf(false) }
    LaunchedEffect(live, webLive, ui.pip.mode) {
        live?.let {
            lastFrame = it
            if (webLive) lastFrameWasWeb = true
            else if (ui.pip.mode != PipMode.Done) lastFrameWasWeb = false
        }
    }
    val frame = live ?: lastFrame.takeIf { ui.pip.visible && ui.pip.mode == PipMode.Done }
    val webContent = if (ui.pip.mode == PipMode.Done) lastFrameWasWeb else webLive
    val botUi = botUiEnabled(LocalContext.current)
    val botUiId = if (botUi) vm.botUiConversationId() else null
    var input by if (botUiId != null) rememberBotUiDraft(botUiId) else rememberChatDraft()
    // WOOWTECH fork (owner 2026-12-25): what another app shared to "this device's Mika" (BotShareInActivity) goes into the
    // composer — text after the draft, files on the existing attachment tray — once no task is running. The user still sends.
    if (com.wangzan101.mika.BuildConfig.WOOWTECHBOT_ENABLED) {
        val shared by com.wangzan101.mika.woowbot.BotShareInbox.forMika.collectAsState()
        val shareContext = LocalContext.current
        var shareWaitToldFor by remember { mutableStateOf<String?>(null) }
        // attachEnabled is a key too: it starts false and turns true only once the view model has read sandboxReady, so a
        // share that arrives on a cold start would otherwise be taken (and its files dropped) before attaching is possible.
        LaunchedEffect(shared?.id, ui.composer, ui.importing, ui.attachEnabled) {
            val handoff = shared ?: return@LaunchedEffect
            if (ui.composer != ComposerMode.Idle || ui.importing) {
                if (shareWaitToldFor != handoff.id) {
                    shareWaitToldFor = handoff.id
                    Toast.makeText(shareContext, shareContext.getString(R.string.bot_share_in_mika_waiting), Toast.LENGTH_LONG).show()
                }
                return@LaunchedEffect
            }
            // Files need attaching enabled. Leave the hand-off in the inbox meanwhile (peek, do not take): this effect restarts
            // as soon as attachEnabled turns true. Only when it stays false past the wait (this device has no attachment
            // workspace) is the text taken alone, with the "only the text was added" notice below.
            if (handoff.files.isNotEmpty() && !ui.attachEnabled) delay(SHARE_IN_ATTACH_WAIT_MS)
            val taken = com.wangzan101.mika.woowbot.BotShareInbox.takeMika(handoff.id) ?: return@LaunchedEffect
            if (taken.text.isNotEmpty()) input = if (input.isBlank()) taken.text else input.trimEnd() + "\n" + taken.text
            if (taken.files.isNotEmpty()) {
                // Same path as the attachment panel: names and sizes now, copied into the conversation when sent.
                if (ui.attachEnabled) vm.attach(taken.files.map { it.uri })
                else Toast.makeText(shareContext, shareContext.getString(R.string.bot_share_in_mika_no_files), Toast.LENGTH_LONG).show()
            }
        }
    }
    var voiceHolding by remember { mutableStateOf(false) }
    var editRequest by remember { mutableIntStateOf(0) }
    var composerHeight by rememberSaveable { mutableIntStateOf(0) }
    var topHeight by rememberSaveable { mutableIntStateOf(0) }
    val density = LocalDensity.current
    val listState = rememberLazyListState()
    val scope = rememberCoroutineScope()

    // 只有原本跟着最新消息时才继续跟随。这个状态与列表位置一起跨页面保存。
    var followingTail by rememberSaveable { mutableStateOf(true) }
    var previousScrollMarker by rememberSaveable { mutableStateOf<String?>(null) }
    var previousConversation by rememberSaveable { mutableStateOf<String?>(null) }
    val tailThresholdPx = with(density) { 240.dp.roundToPx() }
    LaunchedEffect(listState, tailThresholdPx) {
        var wasScrolling = false
        snapshotFlow { listState.isScrollInProgress to listState.nearTail(tailThresholdPx) }.collect { (scrolling, nearTail) ->
            if (scrolling || wasScrolling) followingTail = nearTail
            wasScrolling = scrolling
        }
    }

    // 返回聊天时同一条内容不重新滚动；新进展仅在跟随末尾时滚动。
    val last = ui.exchanges.lastOrNull()
    val scrollMarker = "${ui.conversationId}:${ui.exchanges.size}:${last?.steps?.size}:${last?.steers?.size}:${last?.status?.hashCode()}:${ui.blocked?.hashCode()}"
    LaunchedEffect(scrollMarker) {
        if (previousScrollMarker == scrollMarker) return@LaunchedEffect
        val firstEntry = previousScrollMarker == null
        val changedConversation = previousConversation != ui.conversationId
        previousScrollMarker = scrollMarker
        previousConversation = ui.conversationId
        if (changedConversation) followingTail = true
        if (!firstEntry && !changedConversation && !followingTail) return@LaunchedEffect
        // WOOWTECH fork: this runs before the frame's layout, when the list still holds the previous conversation, or nothing
        // yet if the chat opens with its conversation already loaded (the app opening on the inbox, then 返回對話). Wait for a
        // layout of this content, so the chat starts at its latest message as woowtechbot's does.
        if (botUi) {
            withFrameNanos { }
            snapshotFlow { listState.layoutInfo.totalItemsCount }.first { it > 0 }
        }
        val count = listState.layoutInfo.totalItemsCount
        if (count > 0) {
            if (firstEntry || changedConversation || reduceMotion) listState.scrollToItem(count - 1)
            else listState.animateScrollToItem(count - 1)
        }
    }
    // 流式文字增长时跟住底部；用户主动向上翻看过程时不拉回去。
    LaunchedEffect(last?.draft?.length) {
        if (last?.draft.isNullOrEmpty() || !followingTail || listState.isScrollInProgress) return@LaunchedEffect
        val layout = listState.layoutInfo
        val end = layout.totalItemsCount - 1
        val draft = layout.visibleItemsInfo.firstOrNull { it.index == end } ?: return@LaunchedEffect
        val tailGap = draft.offset + draft.size - layout.viewportEndOffset
        if (tailGap > with(density) { 240.dp.roundToPx() }) return@LaunchedEffect
        val viewport = layout.viewportEndOffset - layout.viewportStartOffset
        val offset = (draft.size - viewport + with(density) { 12.dp.roundToPx() }).coerceAtLeast(0)
        listState.scrollToItem(end, offset)
    }

    // 输入栏变高(多半是输入法弹起,也可能是附件、多行输入):原本跟着最新消息时,对话流一起往上顶同样的距离,
    // 最后一条仍贴着输入栏;用户正往上翻看时不动。变矮时列表到底自己会收回来。
    var lastComposerHeight by remember { mutableIntStateOf(composerHeight) }
    LaunchedEffect(composerHeight) {
        val grown = composerHeight - lastComposerHeight
        lastComposerHeight = composerHeight
        if (grown > 0 && followingTail && !listState.isScrollInProgress) listState.scrollBy(grown.toFloat())
    }

    // 已结束各轮的运行小结:每轮结束那一行写这一轮的 token,顶栏闲着时写这个对话合起来的
    val endedRuns = ui.exchanges.filter { !it.status.isActive() }.mapNotNull { it.runId }
    val runMetrics = rememberRunMetrics(endedRuns)
    // WOOWTECH fork (spec §2.2, §2.6): the day lines and the "工作了 X" chips come with the run records, a moment after the chat
    // is laid out, and grow it above its end; a chat that follows its end goes back there.
    if (botUi) LaunchedEffect(runMetrics) {
        if (runMetrics.isEmpty() || !followingTail) return@LaunchedEffect
        withFrameNanos { }
        val count = listState.layoutInfo.totalItemsCount
        if (count > 0 && followingTail && !listState.isScrollInProgress) listState.scrollToItem(count - 1)
    }

    val c = MikaTheme.colors
    // WOOWTECH fork: woowtechbot's composer has no blur, so nothing records the chat behind it.
    val backdrop = if (botUi) null else rememberGlassBackdrop()
    val context = LocalContext.current
    /** 长按了的那条消息;菜单开着(收起的动画放完才清掉)。 */
    var menu by remember { mutableStateOf<MessageTarget?>(null) }
    /** 选了「选择文字」的那条:它换回系统的长按选中;换对话时清掉。 */
    var selecting by remember(ui.conversationId) { mutableStateOf<String?>(null) }
    /** 菜单出现的进度:0 是没有,1 是完全出来;关了动画时直接到位。 */
    val lift = remember { Animatable(0f) }
    LaunchedEffect(menu) {
        if (menu != null) {
            if (reduceMotion) lift.snapTo(1f) else lift.animateTo(1f, tween(MENU_IN_MS, easing = MikaMotion.Decelerate))
        }
    }
    /** 收起菜单:倒着放一遍出现的动画,放完再清掉;[then] 当场做。 */
    fun closeMenu(then: () -> Unit = {}) {
        then()
        scope.launch {
            if (reduceMotion) lift.snapTo(0f) else lift.animateTo(0f, tween(MENU_OUT_MS, easing = MikaMotion.Decelerate))
            menu = null
        }
    }
    val menuHost = remember(selecting) { MessageMenuHost(selecting) { menu = it } }
    val menuOpen = menu != null
    // WOOWTECH fork: on a wide window the conversation is a centred column at most 720 dp wide (iOS parity); the list
    // itself stays full width so the margins scroll. A docked inbox takes its own width first, and so does a docked bot panel.
    val chatWidth = windowWidth() - (if (LocalBotUiInboxDocked.current) Adaptive.DockWidth + 1.dp else 0.dp) -
        (if (LocalBotUiPanel.current?.docked == true) Adaptive.PanelWidth else 0.dp)
    // WOOWTECH fork (owner 2026-11-29, chat-settings-alignment-spec §2): woowtechbot's chat column is 20 in from each side and
    // spaces every message 12 apart; the conversation's name and colour reach the bubbles, the work row and the composer; a
    // day line goes before each day's first turn (its start time, or its run record's for older turns).
    val side = Adaptive.side(chatWidth, if (botUi) 20.dp else 16.dp)
    val identity = if (botUi) rememberBotUiIdentity(vm, ui).value else null
    val look = identity?.let { BotUiChatLook(it.first, it.second) }
    val starts = if (botUi) ui.exchanges.map { ex -> ex.startedAt.takeIf { it > 0 } ?: ex.runId?.let { runMetrics[it]?.startedAtMs }?.takeIf { it > 0 } } else emptyList()
    val dayLines = remember(starts) { BotUiFormat.daySeparators(starts, ZoneId.systemDefault()) }
    // The site's 重試 on the last turn's error card or stop line sends the same words again (only plain words, while idle).
    val retry: (() -> Unit)? = last?.takeIf { botUi && canRetryBotUi(ui) }?.let { ex ->
        { vm.retryBotUi(ui.conversationId, ex.goal, check); Unit }
    }
    PageBackground {
        CompositionLocalProvider(LocalMessageMenu provides menuHost, LocalBotUiChatLook provides look) {
            LazyColumn(
                Modifier.fillMaxSize().behindMenu(menuOpen) { lift.value }.voiceDim(voiceHolding, reduceMotion).glassSource(backdrop)
                    .then(if (botUi) Modifier.testTag("bot_ui_chat_list") else Modifier),
                state = listState,
                contentPadding = with(density) {
                    PaddingValues(
                        start = side, end = side, top = topHeight.toDp() + (if (botUi) 8.dp else 4.dp), bottom = composerHeight.toDp() + 12.dp,
                    )
                },
                verticalArrangement = if (botUi) Arrangement.spacedBy(12.dp) else Arrangement.Top,
            ) {
                if (ui.exchanges.isEmpty() && ui.blocked == null) {
                    item("empty") { EmptyState(ui.conversationId) { input = it } }
                }
                ui.exchanges.forEachIndexed { i, ex ->
                    val backgroundNote = i == ui.exchanges.lastIndex && ui.operatingPhone
                    val tokens = ConversationTokens.turn(ex.runId?.let(runMetrics::get))
                    if (botUi) botUiExchange(
                        i, ex, ui.conversationId, ui.takeoverStage, vm, reduceMotion, backgroundNote, openRun, loadSource, openSource, kept,
                        tokens = tokens, dayAt = starts.getOrNull(i)?.takeIf { i in dayLines },
                        workedMs = ex.elapsedMs ?: ex.runId?.let { runMetrics[it]?.totalMs }?.takeIf { it > 0 },
                        onRetry = retry.takeIf { i == ui.exchanges.lastIndex },
                    ) else exchange(
                        i, ex, ui.conversationId, ui.takeoverStage, vm, reduceMotion, backgroundNote, openRun, loadSource, openSource, kept,
                        tokens = tokens,
                    )
                }
                if (phoneSetupNeeded && ui.exchanges.isNotEmpty()) item("phone-setup") { PhoneSetupLine(openPhoneSetup) }
                if (connectNudge && openConnect != null && ui.blocked == null) item("connect-ai") { ConnectAiLine(openConnect) }
                ui.blocked?.let { problems ->
                    item("blocked") {
                        // WOOWTECH fork (model onboarding 12/27): 只缺 AI 时按钮写「连接 AI」,一下就到「连接 AI」第 1 页;
                        // 还缺别的(例如无障碍没开)照旧「去设置」,在设定首页一次看到全部问题(审查修正 12/27)
                        val needsAi = openConnect != null && ConnectFlow.blockedNeedsAi(problems)
                        NeedCard(
                            stringResource(R.string.chat_cannot_start),
                            stringResource(R.string.chat_missing, problems.joinToString(stringResource(R.string.list_sep)) { StatusCopy.banner(it).title }),
                        ) {
                            CardButton(stringResource(R.string.ok_got_it), onClick = vm::dismissBlocked)
                            CardButton(
                                if (needsAi) ConnectCopy.CONNECT_AI else stringResource(R.string.chat_go_settings), primary = true,
                                onClick = { vm.dismissBlocked(); if (needsAi && openConnect != null) openConnect() else openSettings() },
                            )
                        }
                    }
                }
            }
        }

        // 没有任务在跑、这个对话留着一页在后台运行时:顶栏写「后台保持着 1 个网页」;都没有时写这个对话用了多少 token
        // (对话合计只在最后这一行,不要它时删掉这一行)
        val sub: Pair<String, ChatCopy.Tone?>? = ChatCopy.subtitle(last, last?.let(vm::livePlace))
            ?: kept?.let { ChatCopy.KEPT_PAGE to ChatCopy.Tone.Ok }
            ?: ChatTokensCopy.conversationSubtitle(endedRuns, runMetrics)?.let { it to null }
        Column(Modifier.behindMenu(menuOpen) { lift.value }.onSizeChanged { topHeight = it.height }) {
            if (botUiEnabled(context)) {
                BotUiChatHeader(vm, ui, sub?.first, onOpenDrawer)
            } else TopBar(
                ChatCopy.APP_TITLE,
                left = MikaIcons.Menu, leftLabel = stringResource(R.string.chat_menu), onLeft = onOpenDrawer,
                // 别的对话里还有任务在跑(并行时):菜单上一个小圆点,侧栏「进行中」里能切过去
                leftBadge = others.isNotEmpty(),
                right = { BarIconButton(MikaIcons.New, stringResource(R.string.chat_new), { vm.newConversation() }, enabled = vm.canSwitch()) },
                subtitle = sub?.first,
                subtitleColor = when (sub?.second) {
                    ChatCopy.Tone.Accent -> c.accent
                    ChatCopy.Tone.Warn -> c.warn
                    ChatCopy.Tone.Ok -> c.ok
                    null -> Color.Unspecified
                },
            )
        }

        Composer(
            Modifier.align(Alignment.BottomCenter).behindMenu(menuOpen) { lift.value }.onSizeChanged { composerHeight = it.height },
            backdrop = backdrop,
            text = input,
            onText = { input = it },
            mode = ui.composer,
            hasHistory = ui.exchanges.isNotEmpty(),
            onSend = { if (vm.send(input, check)) input = "" },
            onStop = vm::cancel,
            // WOOWTECH fork: the model and voice entries moved from this panel to the "+" menu (woowtechbot's), which opens it as
            // 照片與檔案.
            attachPanel = if (ui.attachEnabled && ui.composer == ComposerMode.Idle) ({
                AttachPanelHost(ui.attachments, onPicked = vm::attach, onToggle = vm::toggleAttachment)
            }) else null,
            messageTo = look?.name,
            sendColors = look?.bubble,
            botModels = if (botUi) onBotModels else null,
            attachments = ui.attachments,
            importing = ui.importing,
            rejected = ui.rejectedAttachments,
            overLimit = ui.overLimit,
            reduceMotion = reduceMotion,
            onRemove = vm::removeAttachment,
            onDismissRejected = vm::dismissRejected,
            quote = ui.quote,
            onRemoveQuote = vm::clearQuote,
            voice = voice,
            // 说的话接在已有的字后面;任务在跑时发出去就是插话
            onVoiceText = { input = HoldToTalk.join(input, it) },
            onPickSpeech = openSpeechModel,
            steerTarget = last?.goal?.let(ChatCopy::plainTitle),
            onVoiceHolding = { voiceHolding = it },
            editRequest = editRequest,
        )

        // WOOWTECH fork (spec §2.12): 跳至最新 while the latest message is out of sight, 8 above the composer's bar.
        if (botUi) {
            val awayFromEnd by remember(tailThresholdPx) { derivedStateOf { listState.canScrollForward && !listState.nearTail(tailThresholdPx) } }
            BotUiJumpToLatest(
                visible = awayFromEnd && ui.exchanges.isNotEmpty(),
                onClick = {
                    followingTail = true
                    scope.launch {
                        val count = listState.layoutInfo.totalItemsCount
                        if (count > 0) {
                            if (reduceMotion) listState.scrollToItem(count - 1) else listState.animateScrollToItem(count - 1)
                            listState.scrollBy(JUMP_TO_END_PX)
                        }
                    }
                },
                modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = with(density) { composerHeight.toDp() }),
            )
        }

        AgentPip(
            pip = ui.pip,
            frame = frame,
            webContent = webContent,
            reduceMotion = reduceMotion,
            topInset = topHeight.toFloat(),
            bottomInset = composerHeight.toFloat(),
            onExpand = vm::expandPip,
            onCollapse = vm::collapsePip,
            // 关掉小画面:这个任务结束前只剩右下角的小按钮;提示一句还能去哪看
            onClose = {
                vm.closePip()
                Toast.makeText(context, context.getString(R.string.pip_closed_hint), Toast.LENGTH_SHORT).show()
            },
            onReopen = vm::reopenPip,
            onUnmute = vm::unmutePip,
            // 要你处理时点小窗:收起,滚到要你处理的那张卡片(在最后一问一答里,它后面只可能还有文件卡片和去设置那一行)
            onAttention = {
                vm.attendPip()
                val count = listState.layoutInfo.totalItemsCount
                // WOOWTECH fork: in woowtechbot's order the work row follows the card (and its files).
                val after = (if (last?.files?.isNotEmpty() == true) 1 else 0) + (if (phoneSetupNeeded) 1 else 0) + (if (botUi) 1 else 0)
                val card = count - 1 - after
                if (card >= 0) scope.launch { if (reduceMotion) listState.scrollToItem(card) else listState.animateScrollToItem(card) }
            },
        )

        // 长按消息的菜单盖在最上面:复制纯文字;引用放到输入框上方;选择文字让那条换回系统的长按选中;
        // 已经答完的一轮还能从这里分支
        menu?.let { m ->
            val pending = withdrawableSteer(ui.exchanges, m.key)
            val canEdit = input.isBlank() && ui.quote == null && ui.attachments.isEmpty() && !ui.importing
            val branchTurn = vm.branchTurn(m.key)
            val retryTurn = vm.retryTurn(m.key)
            MessageMenu(
                m, progress = { lift.value },
                onCopy = { closeMenu { copyMessage(context, m.text) } },
                onQuote = { closeMenu { vm.quote(m.from, m.text) } },
                onSelect = {
                    closeMenu {
                        selecting = m.key
                        Toast.makeText(context, context.getString(R.string.chat_select_hint), Toast.LENGTH_SHORT).show()
                    }
                },
                onDismiss = { closeMenu() },
                onBranch = branchTurn?.let { turn -> {
                    closeMenu {
                        scope.launch {
                            val id = vm.branchFrom(turn)
                            val copy = vm.branchCopy.value
                            val message = when {
                                id == null -> R.string.chat_branch_failed
                                copy?.truncated == true -> R.string.chat_branch_attachments_skipped
                                else -> R.string.chat_branch_done
                            }
                            if (id != null) input = ""
                            withContext(Dispatchers.Main.immediate) {
                                Toast.makeText(context, context.getString(message), Toast.LENGTH_SHORT).show()
                            }
                            vm.clearBranchCopy()
                        }
                    }
                } },
                onBranchRetry = retryTurn?.let { turn -> {
                    closeMenu {
                        scope.launch {
                            val result = vm.branchBefore(turn)
                            val message = when {
                                result == null -> R.string.chat_branch_failed
                                result.needsReattach -> R.string.chat_branch_attachments_readd
                                vm.branchCopy.value?.truncated == true -> R.string.chat_branch_attachments_skipped
                                else -> R.string.chat_branch_done
                            }
                            if (result != null) input = result.prefill
                            withContext(Dispatchers.Main.immediate) {
                                Toast.makeText(context, context.getString(message), Toast.LENGTH_SHORT).show()
                            }
                            vm.clearBranchCopy()
                        }
                    }
                } },
                onEdit = if (pending != null && canEdit && editableSteer(pending.text)) ({ closeMenu {
                    vm.editSteer(pending.id)?.let { input = it; editRequest++ }
                } }) else null,
                onWithdraw = pending?.let { n -> ({ closeMenu { vm.withdrawSteer(n.id) } }) },
            )
        }
    }
}

/** 最后一项可能是一段很长的答复，仅仅看到它的开头不代表用户正在看末尾。 */
private fun LazyListState.nearTail(thresholdPx: Int): Boolean {
    val layout = layoutInfo
    val end = layout.totalItemsCount - 1
    val tail = layout.visibleItemsInfo.firstOrNull { it.index == end } ?: return false
    return tail.offset + tail.size - layout.viewportEndOffset <= thresholdPx
}

// ---------- 空对话 ----------

/** 问候、一句「想让 Mika 做什么？」和一列示例;点示例把它填进输入框,改好了再发。 */
@Composable
private fun EmptyState(conversation: String?, onPick: (String) -> Unit) {
    val c = MikaTheme.colors
    val hour = remember(conversation) { LocalTime.now().hour }
    Column(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(start = 8.dp, end = 8.dp, top = 52.dp)) {
            Text(ChatCopy.greeting(hour), style = MikaType.LargeTitle, color = c.ink)
            Text(ChatCopy.EMPTY_PROMPT, Modifier.padding(top = 6.dp), style = EmptyLead, color = c.ink2)
        }
        MikaCard(Modifier.padding(top = 28.dp)) {
            ChatCopy.examples.forEachIndexed { i, ex ->
                ExampleRow(exampleIcon(ex.kind), ex.text, first = i == 0) { onPick(ex.text) }
            }
        }
    }
}

internal fun exampleIcon(kind: ChatCopy.ExampleKind): ImageVector = when (kind) {
    ChatCopy.ExampleKind.App -> MikaIcons.Apps
    ChatCopy.ExampleKind.Web -> MikaIcons.Globe
    ChatCopy.ExampleKind.File -> MikaIcons.Doc
    ChatCopy.ExampleKind.Schedule -> MikaIcons.Clock
    ChatCopy.ExampleKind.Device -> MikaIcons.Alarm
}

@Composable
private fun ExampleRow(icon: ImageVector, text: String, first: Boolean, onClick: () -> Unit) {
    val c = MikaTheme.colors
    Row(
        Modifier.fillMaxWidth()
            .then(if (first) Modifier else Modifier.drawBehind {
                val y = 0.25.dp.toPx()
                drawLine(c.hair, Offset(52.dp.toPx(), y), Offset(size.width, y), strokeWidth = 0.5.dp.toPx())
            })
            .clickable(role = Role.Button, onClick = onClick)
            .heightIn(min = 56.dp)
            .padding(horizontal = 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Icon(icon, null, Modifier.size(MikaSize.Icon), tint = c.ink2)
        Text(text, Modifier.weight(1f), style = ExampleText, color = c.ink)
    }
}

// ---------- 一问一答 ----------

private fun LazyListScope.exchange(
    index: Int, ex: Exchange, conversationId: String?, stage: Takeover.Stage, vm: ChatViewModel, reduceMotion: Boolean, backgroundNote: Boolean,
    openRun: (String) -> Unit, loadSource: suspend (String) -> EvidenceSource?, openSource: (String?, String?) -> Unit,
    kept: KeptPage? = null,
    /** 这一轮用了多少 token(结束后、读到运行小结时才有)。 */
    tokens: Long? = null,
) {
    if (ex.goal.isNotEmpty()) item("u$index") { UserBubble(ex.goal, conversationId, key = "u$index") }
    val active = ex.status.isActive()
    val answering = ex.status == ExchangeStatus.Working && !ex.draft.isNullOrBlank()
    if (active) {
        if (!answering) item("s$index") { WorkBlock(ex, reduceMotion, backgroundNote, openRun) }
    } else if (ex.steps.isNotEmpty() || ex.runId != null) {
        item("s$index") { DoneLine(ex, reduceMotion, openRun, tokens) }
    }
    // 任务进行中插的话:用户的原话,下面一行小字说它的去向。
    // 插话之前已经说完的回复照常显示;插话打断的那段留在原处(淡色、标「被你的新消息打断」);接着才是插话。
    // 还没交给模型的插话排在正在长出来的回答后面:那段回答是它到之前就在写的,不是对它的回复。
    fun steer(n: SteerNote) {
        n.finished?.takeIf(String::isNotBlank)?.let { done -> item("a$index-${n.id}") { FinishedReply(done, "a$index-${n.id}") } }
        n.interrupted?.takeIf(String::isNotBlank)?.let { cut -> item("i$index-${n.id}") { InterruptedReply(cut) } }
        item("m$index-${n.id}") { UserBubble(n.text, conversationId, steerLabel(n.state), "m$index-${n.id}") }
    }
    val (joined, waiting) = steersAroundDraft(ex.steers)
    joined.forEach(::steer)
    ex.draft?.takeIf(String::isNotBlank)?.let { draft -> item("d$index") { DraftText(draft, ex.waitingForModel) } }
    waiting.forEach(::steer)
    item("r$index") { StatusCard(ex.status, stage, vm, ex.runId, loadSource, openSource, "r$index") }
    // 这一轮结束后留在后台运行的那一页:还开着是绿色一行(能关),关了是一句原因
    keptPageRow(index, ex, kept, vm::closeKeptPage)
    if (ex.files.isNotEmpty()) item("f$index") { FileCards(ex.files) }
    learningNotes(index, ex, vm)
}

/**
 * WOOWTECH fork (owner 2026-11-29, chat-settings-alignment-spec §2): one exchange in woowtechbot's order. The day line, the user's
 * bubble, the reply (or the card that needs you), its files, then the digest chip; while the turn runs its work row comes last.
 * Every item draws something, since the list spaces items 12 apart.
 */
private fun LazyListScope.botUiExchange(
    index: Int, ex: Exchange, conversationId: String?, stage: Takeover.Stage, vm: ChatViewModel, reduceMotion: Boolean, backgroundNote: Boolean,
    openRun: (String) -> Unit, loadSource: suspend (String) -> EvidenceSource?, openSource: (String?, String?) -> Unit,
    kept: KeptPage?, tokens: Long?, dayAt: Long?, workedMs: Long?, onRetry: (() -> Unit)?,
) {
    if (dayAt != null) item("day$index") { BotUiDaySeparator(dayAt) }
    if (ex.goal.isNotEmpty()) item("u$index") { UserBubble(ex.goal, conversationId, key = "u$index") }
    val active = ex.status.isActive()
    val answering = ex.status == ExchangeStatus.Working && !ex.draft.isNullOrBlank()
    fun steer(n: SteerNote) {
        n.finished?.takeIf(String::isNotBlank)?.let { done -> item("a$index-${n.id}") { FinishedReply(done, "a$index-${n.id}") } }
        n.interrupted?.takeIf(String::isNotBlank)?.let { cut -> item("i$index-${n.id}") { InterruptedReply(cut) } }
        item("m$index-${n.id}") { UserBubble(n.text, conversationId, steerLabel(n.state), "m$index-${n.id}") }
    }
    val (joined, waiting) = steersAroundDraft(ex.steers)
    joined.forEach(::steer)
    ex.draft?.takeIf(String::isNotBlank)?.let { draft -> item("d$index") { DraftText(draft, ex.waitingForModel) } }
    waiting.forEach(::steer)
    if (ex.status != ExchangeStatus.Working) {
        item("r$index") { StatusCard(ex.status, stage, vm, ex.runId, loadSource, openSource, "r$index", onRetry) }
    }
    if (ex.files.isNotEmpty()) item("f$index") { FileCards(ex.files) }
    if (active) {
        if (!answering) item("s$index") { BotUiWorkBlock(ex, reduceMotion, backgroundNote, openRun) }
    } else if (ex.steps.isNotEmpty() || ex.runId != null) {
        item("s$index") { BotUiDoneLine(ex, reduceMotion, openRun, tokens, workedMs) }
    }
    keptPageRow(index, ex, kept, vm::closeKeptPage)
    learningNotes(index, ex, vm)
}

/** WOOWTECH fork: 重試 sends a failed or stopped turn's words again only when they are plain words (no page, quote, file or screen). */
internal fun botUiRetryable(ex: Exchange): Boolean {
    if (ex.status !is ExchangeStatus.Failed && ex.status !is ExchangeStatus.Cancelled) return false
    // Replaying only the original goal would omit corrections made during the turn.
    if (ex.steers.isNotEmpty() || (ex.status as? ExchangeStatus.Cancelled)?.summarizing == true) return false
    if (ex.goal.isBlank() || UserScreenMessage.has(ex.goal)) return false
    val paged = AttachedPage.parse(ex.goal)
    if (paged.page != null) return false
    val quoted = QuoteMessage.parse(paged.words)
    return quoted.quote == null && !AttachmentMessage.parse(quoted.words).hasAttachments
}

/**
 * 插话分成两段:第一句还没交给模型的([SteerState.unconsumed])之前的,和它连同之后的。
 * 正在长出来的回答排在两段中间。
 */
internal fun steersAroundDraft(steers: List<SteerNote>): Pair<List<SteerNote>, List<SteerNote>> {
    val visible = steers.filterNot { it.state == SteerState.Withdrawn }
    val first = visible.indexOfFirst { it.state.unconsumed }.let { if (it < 0) visible.size else it }
    return visible.take(first) to visible.drop(first)
}

/**
 * 长按的 [key] 是进行中那一问一答里、模型还没取走的手机插话时给出它,菜单据此提供撤回和编辑(编辑另看 [editableSteer])。
 * 电脑追加的([SteerNote.remote])不给:编辑会把只归当前任务的话变成手机插话、可能转成下一件事;撤不撤由电脑定。
 */
internal fun withdrawableSteer(exchanges: List<Exchange>, key: String): SteerNote? = exchanges.mapIndexedNotNull { i, ex ->
    if (ex.status.isActive()) ex.steers.firstOrNull { key == "m$i-${it.id}" && it.state.unconsumed && !it.remote } else null
}.firstOrNull()

private fun ExchangeStatus.isActive() =
    this !is ExchangeStatus.Done && this !is ExchangeStatus.Failed && this !is ExchangeStatus.Cancelled

/**
 * 用户的话:蓝色气泡,圆角 20、右下尾角 6,最宽八成。[note] 是插话的去向。
 * 带着用户此刻的屏幕时上面是截图缩略图和「你此刻的屏幕 · App · 时刻」,附言在下面的气泡里(见 [UserMessage])。
 * 带着附件时上面是照片格子和文件卡片(见 [SentAttachments]),点开在 App 里的查看页看;写的话在下面另起一个气泡,路径那几行不显示。
 * 引用了前面的消息时最上面是引的那条(见 [SentQuote])。长按气泡弹出复制 / 引用 / 选择文字([key] 认是哪一条,见 [MessageArea])。
 * 在浏览器页上对着一页问的,最上面是「网页 · 网站」和选中的字(见 [SentPage]),页面说明那几行不显示。
 */
@Composable
internal fun UserBubble(text: String, conversationId: String?, note: String? = null, key: String = "") {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    // WOOWTECH fork (owner 2026-11-29, spec §1.2, §2.4): woowtechbot's advanced-mode bubble: the conversation colour as a gradient
    // (top right to bottom left) with a 1 dp light line along the top, 22 / 16 corners all round, at most min(560, 80 %),
    // 16 x 10 inside, 15/26.25 text in the bubble's ink; the note on where a mid-turn message went sits inside it.
    val botUi = botUiEnabled(context)
    val bubbleShape = if (botUi) RoundedCornerShape(BotUiRadius.bubble(MikaTheme.colors)) else MikaShapes.UserBubble
    val bubble = if (botUi) botUiBubble() else null
    val paged = remember(text) { AttachedPage.parse(text) }
    val quoted = remember(text) { QuoteMessage.parse(paged.words) }
    val attached = remember(text) { AttachmentMessage.parse(quoted.words) }
    val showsBubble = (!attached.hasAttachments || attached.words.isNotEmpty()) && (paged.page == null || quoted.words.isNotEmpty())
    BoxWithConstraints(
        Modifier.fillMaxWidth().then(if (botUi) Modifier else Modifier.padding(top = 12.dp, bottom = 14.dp)), contentAlignment = Alignment.CenterEnd,
    ) {
        val max = if (botUi) minOf(maxWidth * 0.8f, 560.dp) else maxWidth * 0.8f
        Column(horizontalAlignment = Alignment.End) {
            paged.page?.let { SentPage(it, max) }
            quoted.quote?.let { SentQuote(it, max) }
            if (attached.hasAttachments) {
                SentAttachments(attached, conversationId, max) { item ->
                    val id = conversationId ?: return@SentAttachments
                    scope.launch {
                        if (!AttachFiles.openSent(context, id, item.path)) withContext(Dispatchers.Main.immediate) {
                            Toast.makeText(context, AttachCopy.GONE, Toast.LENGTH_SHORT).show()
                        }
                    }
                }
            }
            if (attached.hasAttachments && attached.words.isNotEmpty()) Spacer(Modifier.size(6.dp))
            if (showsBubble) UserMessage(conversationId, attached.words.takeIf { attached.hasAttachments } ?: quoted.words, ChatThumbWidth) { words ->
                val colors = MikaTheme.colors
                if (bubble != null) {
                    val ink = Color(bubble.ink)
                    val brush = remember(bubble) { CornerGradient(Color(bubble.background), Color(bubble.deep)) }
                    CompositionLocalProvider(LocalTextSelectionColors provides TextSelectionColors(ink, ink.copy(alpha = 0.35f))) {
                        MessageArea(
                            key, QuoteMessage.From.You, words, "selectable-user",
                            Modifier.widthIn(max = max).background(brush, bubbleShape).topHighlight(bubbleShape, BubbleHighlight),
                            lifted = { LiftedMessage(bubbleShape, brush) { BotUiUserText(words, note, bubble, null) } },
                        ) { BotUiUserText(words, note, bubble, key) }
                    }
                } else {
                    // 选择文字时蓝底上选中的底色用白色半透明,把手照旧是蓝色(画在气泡外面)
                    CompositionLocalProvider(LocalTextSelectionColors provides TextSelectionColors(colors.accent, colors.onAccent.copy(alpha = 0.35f))) {
                        MessageArea(
                            key, QuoteMessage.From.You, words, "selectable-user",
                            Modifier.widthIn(max = max).background(colors.accent, bubbleShape),
                            lifted = { LiftedMessage(bubbleShape, colors.accent) { UserBubbleText(words) } },
                        ) { UserBubbleText(words) }
                    }
                }
            }
            if (bubble == null || !showsBubble) note?.let { Text(it, Modifier.padding(top = 3.dp, end = 4.dp), style = MikaType.Hint, color = MikaTheme.colors.ink3) }
        }
    }
}

@Composable
private fun UserBubbleText(words: String) {
    Text(words, Modifier.padding(horizontal = 14.dp, vertical = 10.dp), style = BubbleText, color = MikaTheme.colors.onAccent)
}

/** The bubble's top line, `inset 0 1px #ffffff29`. */
private val BubbleHighlight = Color(0x29FFFFFF)

/**
 * WOOWTECH fork (spec §2.4): the text inside woowtechbot's user bubble. More than 600 characters or 8 lines fold to 160 dp,
 * fading out, with 顯示完整訊息 (13, the bubble's second ink) under it; [note] (where a mid-turn message went) follows in 11 in
 * its third ink. [key] is null for the lifted copy under the long-press menu, which never folds.
 */
@Composable
private fun BotUiUserText(words: String, note: String?, bubble: BotUiBubbleColors, key: String?) {
    val folds = key != null && remember(words) { BotUiFormat.collapsible(words) }
    var full by rememberSaveable(key) { mutableStateOf(false) }
    Column(Modifier.padding(horizontal = 16.dp, vertical = 10.dp)) {
        Text(
            words,
            if (folds && !full) Modifier.heightIn(max = 160.dp).clipToBounds().fadeOutBottom() else Modifier,
            style = BotUiType.Message, color = Color(bubble.ink),
        )
        if (folds) Text(
            stringResource(if (full) R.string.bot_ui_show_less else R.string.bot_ui_show_full),
            Modifier.padding(top = 2.dp).clip(MikaShapes.Pill).clickable(role = Role.Button) { full = !full }.testTag("bot_ui_show_full"),
            style = BotUiType.Body13, color = Color(bubble.secondary),
        )
        note?.let { Text(it, Modifier.padding(top = 2.dp), style = BotUiType.Tiny11, color = Color(bubble.tertiary)) }
    }
}

/** The folded message's last lines fade out, as the site's mask does. */
private fun Modifier.fadeOutBottom(): Modifier = graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
    .drawWithContent {
        drawContent()
        drawRect(Brush.verticalGradient(.55f to Color.Black, 1f to Color.Transparent), blendMode = BlendMode.DstIn)
    }

/** 长按抬起的那条消息:[color] 底、带阴影;太长时(最高半屏)只露开头,下面裁掉。 */
@Composable
private fun LiftedMessage(shape: Shape, color: Color, content: @Composable () -> Unit) {
    Box(
        Modifier.floatShadow(MikaTheme.colors, shape).background(color, shape).clip(shape)
            .wrapContentHeight(Alignment.Top, unbounded = true),
    ) { content() }
}

/** WOOWTECH fork: the lifted copy of a gradient bubble. */
@Composable
private fun LiftedMessage(shape: Shape, brush: Brush, content: @Composable () -> Unit) {
    Box(
        Modifier.floatShadow(MikaTheme.colors, shape).background(brush, shape).clip(shape)
            .wrapContentHeight(Alignment.Top, unbounded = true),
    ) { content() }
}

/** 对话页里截图缩略图的宽。 */
private val ChatThumbWidth = 110.dp

/** 正在生成的回答:和完成后的回答一样放在淡灰底上。 */
@Composable
private fun DraftText(text: String, generating: Boolean) {
    MarkdownText(
        text, answerText().copy(color = MikaTheme.colors.ink),
        if (botUiEnabled(LocalContext.current)) answerFrame() else Modifier.fillMaxWidth().padding(bottom = 12.dp).answerSurface(),
        streaming = generating,
    )
}

/** 插话交给模型之前已经说完的回复:和回答一样的底和字,长按一样能复制、引用、选择文字。 */
@Composable
private fun FinishedReply(text: String, key: String) {
    Box(if (botUiEnabled(LocalContext.current)) Modifier else Modifier.padding(bottom = 4.dp)) {
        AnswerArea(key, text, answerFrame()) {
            MarkdownText(text, answerText().copy(color = MikaTheme.colors.ink), streaming = false)
        }
    }
}

/**
 * Mika 的一段回答:长按弹出复制 / 引用 / 选择文字(见 [MessageArea]),复制、引用的是去掉 Markdown 符号的纯文字;
 * [modifier] 是回答的底,抬起的那张是同样的字放在白卡上。选择文字时选区的把手在单独的弹出窗口里,拖把手不会带出侧栏。
 */
@Composable
private fun AnswerArea(key: String, answer: String, modifier: Modifier, content: @Composable () -> Unit) {
    val plain = remember(answer) { MarkdownModel.toPlainText(answer) }
    // WOOWTECH fork: the lifted copy keeps woowtechbot's bubble shape and padding.
    val botUi = botUiEnabled(LocalContext.current)
    val c = MikaTheme.colors
    MessageArea(
        key, QuoteMessage.From.Mika, plain, "selectable-answer", modifier,
        lifted = {
            LiftedMessage(if (botUi) RoundedCornerShape(BotUiRadius.bubble(c)) else MikaShapes.AnswerBubble, if (botUi) c.answer else c.surface) {
                MarkdownText(
                    answer, answerText().copy(color = c.ink),
                    if (botUi) Modifier.padding(horizontal = 16.dp, vertical = 10.dp) else Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
                    streaming = false,
                )
            }
        },
    ) { content() }
}

/** 被插话打断的那段回复:和回答同样的底,字用次要色,下面一行小字「被你的新消息打断」。 */
@Composable
private fun InterruptedReply(text: String) {
    Column(Modifier.fillMaxWidth().then(if (botUiEnabled(LocalContext.current)) Modifier else Modifier.padding(bottom = 4.dp))) {
        MarkdownText(text, answerText().copy(color = MikaTheme.colors.ink2), answerFrame(), streaming = false)
        Text(stringResource(R.string.steer_interrupted_reply), Modifier.padding(top = 3.dp, start = 4.dp), style = MikaType.Hint, color = MikaTheme.colors.ink3)
    }
}

/** Mika 回答的底:很淡的灰,左下尾角。 */
@Composable
private fun Modifier.answerSurface(): Modifier =
    background(MikaTheme.colors.answer, MikaShapes.AnswerBubble).padding(horizontal = 14.dp, vertical = 12.dp)

/**
 * The reply's frame. WOOWTECH fork (owner 2026-11-29, spec §2.5): woowtechbot's reply bubble hugs its text (at most
 * min(560, 80 %)), card colour, 22 / 16 corners all round with no tail, 16 x 10 inside; elsewhere the full-width answer surface.
 */
@Composable
private fun answerFrame(): Modifier =
    if (botUiEnabled(LocalContext.current)) {
        Modifier.hugAtMost().background(MikaTheme.colors.answer, RoundedCornerShape(BotUiRadius.bubble(MikaTheme.colors)))
            .padding(horizontal = 16.dp, vertical = 10.dp)
    } else Modifier.fillMaxWidth().answerSurface()

/** The reply's type: woowtechbot's 15/26.25 in the woowtech build, 15.5/26 elsewhere. */
@Composable
private fun answerText(): TextStyle = if (botUiEnabled(LocalContext.current)) BotUiType.Message else AnswerText

// ---------- 进度 ----------

/**
 * 进行中:一行状态(转圈 + 此刻的进展 + 用时),下面一条竖线步骤(做完的灰点、当前的蓝点;停下来等你时当前步是橙点)。
 * 在后台操作手机时最下面一行小字。
 */
@Composable
private fun WorkBlock(ex: Exchange, reduceMotion: Boolean, backgroundNote: Boolean, openRun: (String) -> Unit) {
    val c = MikaTheme.colors
    val paused = ChatCopy.paused(ex.status)
    val elapsed = rememberElapsed(ex.startedAt)
    Column(Modifier.fillMaxWidth().padding(bottom = 6.dp)) {
        Row(
            Modifier.fillMaxWidth().heightIn(min = 28.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Spinner(
                Modifier.size(16.dp), spinning = !paused && !reduceMotion,
                track = if (paused) c.warnSoft else c.accentSoft, head = if (paused) c.warnSolid else c.accent,
            )
            Text(
                ChatCopy.progressLine(ex), Modifier.weight(1f), style = NowText, color = c.ink,
                maxLines = 2, overflow = TextOverflow.Ellipsis,
            )
            if (elapsed != null) Text(ChatCopy.clock(elapsed), style = ClockText, color = c.ink3)
        }
        if (ex.steps.isNotEmpty()) StepLine(ex.steps, ex.stepActions, live = true, paused = paused)
        // 跑的时候就能进运行过程(页面按秒接着长);结束后收进「做了 N 步 · 查看过程」那一行
        ex.runId?.let { id ->
            Text(
                stringResource(R.string.chat_view_process),
                Modifier.padding(top = 2.dp).clip(MikaShapes.Pill).clickable(role = Role.Button) { openRun(id) }
                    .padding(horizontal = 4.dp, vertical = 4.dp).testTag("work-view-process"),
                style = DoneText.copy(fontStyle = FontStyle.Italic, textDecoration = TextDecoration.Underline), color = c.ink3,
            )
        }
        if (backgroundNote) {
            Row(
                Modifier.padding(top = 10.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Icon(MikaIcons.Eye, null, Modifier.size(15.dp), tint = c.ink3)
                Text(ChatCopy.BACKGROUND_NOTE, style = NoteText, color = c.ink3)
            }
        }
    }
}

/**
 * WOOWTECH fork (owner 2026-11-29, spec §2.7): a running turn as woowtechbot shows it: its tool steps as rows (the latest few, the
 * rest behind 顯示每個步驟), then the work row last: the conversation's avatar, 工作中 · 12s · what it is doing now. The
 * background note follows in 12/16 secondary with a 13 dp eye.
 */
@Composable
private fun BotUiWorkBlock(ex: Exchange, reduceMotion: Boolean, backgroundNote: Boolean, openRun: (String) -> Unit) {
    val c = MikaTheme.colors
    val paused = ChatCopy.paused(ex.status)
    val elapsed = rememberElapsed(ex.startedAt)
    val working = stringResource(R.string.chat_working)
    val now = liveLine(ex)?.takeIf { it != working }
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (ex.steps.isNotEmpty()) BotUiSteps(ex.steps, ex.stepActions, live = true, paused = paused, reduceMotion = reduceMotion)
        BotUiWorkRow(stringResource(if (paused) R.string.chat_paused else R.string.bot_ui_working), elapsed, now)
        // This app can show the run while it goes; woowtechbot only after. The link stays, in the site's accent text.
        ex.runId?.let { id ->
            Text(
                stringResource(R.string.bot_ui_view_trace),
                Modifier.padding(start = 44.dp).clip(MikaShapes.Pill).clickable(role = Role.Button) { openRun(id) }
                    .padding(horizontal = 4.dp, vertical = 2.dp).testTag("work-view-process"),
                style = BotUiType.Medium12, color = c.accent,
            )
        }
        if (backgroundNote) {
            Row(Modifier.padding(start = 44.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(MikaIcons.Eye, null, Modifier.size(13.dp), tint = c.ink2)
                Text(ChatCopy.BACKGROUND_NOTE, style = BotUiType.Small12, color = c.ink2)
            }
        }
    }
}

/**
 * WOOWTECH fork (spec §2.6): a finished turn's digest chip: 工作了 {time} · its steps · its tokens, and 查看執行過程. A tap on the
 * words still opens this app's step list under it, now as woowtechbot's step rows.
 */
@Composable
private fun BotUiDoneLine(ex: Exchange, reduceMotion: Boolean, openRun: (String) -> Unit, tokens: Long?, workedMs: Long?) {
    var open by rememberSaveable { mutableStateOf(false) }
    val worked = workedMs?.let { stringResource(R.string.bot_ui_worked_for, botUiDuration(it)) }
    val steps = ex.steps.size.takeIf { it > 0 }?.let { botUiSteps(it) }
    val text = listOfNotNull(worked, steps, tokens?.let(ChatTokensCopy::amount)).joinToString(" · ").ifEmpty { null }
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        BotUiDigestChip(
            text,
            onToggle = if (ex.steps.isNotEmpty()) ({ open = !open }) else null,
            toggleLabel = stringResource(if (open) R.string.chat_collapse_steps else R.string.chat_expand_steps),
            onTrace = ex.runId?.let { id -> { openRun(id) } },
        )
        Reveal(open && ex.steps.isNotEmpty(), reduceMotion) { BotUiSteps(ex.steps, ex.stepActions, live = false, paused = false, reduceMotion = reduceMotion) }
    }
}

/** 从 [startedAt] 起的用时,每秒更新;不知道开始时刻(为 0)时为 null。 */
@Composable
private fun rememberElapsed(startedAt: Long): Long? {
    if (startedAt <= 0L) return null
    val now by produceState(System.currentTimeMillis(), startedAt) {
        while (true) {
            value = System.currentTimeMillis()
            delay(1_000L - value % 1_000L)
        }
    }
    return (now - startedAt).coerceAtLeast(0L)
}

private enum class Dot { Done, Current, Paused, Dim }

/**
 * 竖线步骤。[live] 时最后一步按任务此刻的状态标蓝点或橙点;在跑时只列最近 [ChatCopy.VISIBLE_STEPS] 步,
 * 前面的收成一行,点开看全部。
 */
@Composable
private fun StepLine(steps: List<StepRow>, actions: Map<Int, List<StepAction>>, live: Boolean, paused: Boolean) {
    val c = MikaTheme.colors
    var all by rememberSaveable { mutableStateOf(!live) }
    // 哪几步点开了:按这一屏里的序号记,列表变长也不乱
    val expanded = remember { mutableStateMapOf<Int, Boolean>() }
    val hidden = if (all) 0 else (steps.size - ChatCopy.VISIBLE_STEPS).coerceAtLeast(0)
    Column(
        Modifier.padding(top = 6.dp).fillMaxWidth().drawBehind {
            val x = StepRail.toPx()
            drawLine(c.hair, Offset(x, 0f), Offset(x, size.height), strokeWidth = 1.5.dp.toPx())
        },
    ) {
        if (hidden > 0) {
            StepItem(ChatCopy.earlierSteps(hidden), "", Dot.Dim, current = false, link = true, onClick = { all = true })
        }
        steps.drop(hidden).forEachIndexed { i, row ->
            val key = hidden + i
            val isLast = key == steps.lastIndex
            val dot = when {
                live && isLast && paused -> Dot.Paused
                live && isLast && row.state == StepState.Run -> Dot.Current
                row.state == StepState.Dim -> Dot.Dim
                else -> Dot.Done
            }
            val open = expanded[key] == true
            val detail = actions[row.step].orEmpty()
            StepItem(
                row.text, row.subtitle, dot, current = dot == Dot.Current || dot == Dot.Paused,
                actions = detail, open = open,
                // 有具体动作才点得开:点开看这一步实际做了什么、对什么、结果如何
                onClick = if (detail.isEmpty()) null else ({ expanded[key] = !open }),
            )
        }
    }
}

@Composable
private fun StepItem(
    text: String, subtitle: String, dot: Dot, current: Boolean, link: Boolean = false, onClick: (() -> Unit)? = null,
    actions: List<StepAction> = emptyList(), open: Boolean = false,
) {
    val c = MikaTheme.colors
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    Row(
        Modifier.fillMaxWidth()
            .then(
                if (onClick != null) {
                    Modifier.clickable(onClickLabel = stringResource(if (open) R.string.collapse else R.string.chat_expand_steps), onClick = onClick)
                } else Modifier,
            )
            .heightIn(min = 28.dp).padding(vertical = 3.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.width(StepRail * 2), contentAlignment = Alignment.Center) { StepDot(dot) }
        Spacer(Modifier.width(9.dp))
        Column(Modifier.weight(1f)) {
            Text(
                text, style = if (current) StepCurrentText else StepText,
                color = when {
                    link -> c.accent
                    current -> c.ink
                    else -> c.ink2
                },
                maxLines = 2, overflow = TextOverflow.Ellipsis,
            )
            if (subtitle.isNotEmpty()) Text(subtitle, style = MikaType.Hint, color = c.ink3, maxLines = 2, overflow = TextOverflow.Ellipsis)
            // 点开:这一步实际做的几件事,一件一行「做了什么 · 对什么 · 结果」,说法和运行过程页一样
            if (open) actions.forEach { a ->
                Text(
                    ChatCopy.actionLine(a), Modifier.padding(top = 2.dp),
                    style = MikaType.Hint, color = if (a.failed) c.bad else c.ink3, maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
            }
        }
        // 能点开的只有有动作的那些:右边一个小箭头,点开时朝下
        if (actions.isNotEmpty()) DirectionalIcon(
            MikaIcons.Chevron, null,
            Modifier.padding(start = 6.dp).size(12.dp).graphicsLayer { rotationZ = if (open) if (rtl) -90f else 90f else 0f },
            tint = c.ink3,
        )
    }
}

/** 步骤点:8dp 实心;当前步外面一圈 3dp 的淡色光环。 */
@Composable
private fun StepDot(dot: Dot) {
    val c = MikaTheme.colors
    val (fill, ring) = when (dot) {
        Dot.Done -> c.ink3 to null
        Dot.Dim -> c.hair to null
        Dot.Current -> c.accent to c.accentSoft
        Dot.Paused -> c.warnSolid to c.warnSoft
    }
    // 底色先盖住竖线,点才是干净的
    val bg = c.bg
    Box(
        Modifier.size(14.dp).drawBehind {
            val center = Offset(size.width / 2, size.height / 2)
            if (ring != null) {
                drawCircle(bg, 7.dp.toPx(), center)
                drawCircle(ring, 7.dp.toPx(), center)
            }
            drawCircle(fill, 4.dp.toPx(), center)
        },
    )
}

/** 转圈:淡色圆环,顶上一段实色。[spinning] 为假(关了动画、停下来等你)时停在原处。 */
@Composable
internal fun Spinner(modifier: Modifier, spinning: Boolean, track: Color, head: Color) {
    val turn = if (!spinning) 0f else rememberInfiniteTransition(label = "spin").animateFloat(
        0f, 360f, infiniteRepeatable(tween(900, easing = LinearEasing), RepeatMode.Restart), label = "spin",
    ).value
    Box(
        modifier.graphicsLayer { rotationZ = turn }
            .border(2.dp, track, CircleShape)
            .border(
                2.dp,
                Brush.sweepGradient(0f to Color.Transparent, 0.62f to Color.Transparent, 0.63f to head, 0.88f to head, 0.89f to Color.Transparent),
                CircleShape,
            ),
    )
}

/**
 * 结束后过程收成一行:「执行摘要 · 用时 · 1.2 万 Token」(点了在下面展开步骤)和「查看过程」(进时间线)。
 * 没做步骤的(只聊了几句)只写 token;[tokens] 为 null(还没读到小结、服务商没报用量)时不写。
 */
@Composable
private fun DoneLine(ex: Exchange, reduceMotion: Boolean, openRun: (String) -> Unit, tokens: Long? = null) {
    val tokenText = tokens?.let(ChatTokensCopy::amount)
    val c = MikaTheme.colors
    var open by rememberSaveable { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().padding(bottom = 6.dp)) {
        Row(
            Modifier.heightIn(min = 28.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (ex.status is ExchangeStatus.Done) Icon(MikaIcons.Check, null, Modifier.size(16.dp), tint = c.ink3)
            if (ex.steps.isNotEmpty()) {
                Text(
                    stepsSummary(ex) + tokenText?.let { " · $it" }.orEmpty(),
                    Modifier.clickable(onClickLabel = if (open) stringResource(R.string.chat_collapse_steps) else stringResource(R.string.chat_expand_steps)) { open = !open },
                    style = DoneText, color = c.ink3,
                )
            } else if (tokenText != null) {
                Text(tokenText, style = DoneText, color = c.ink3)
            }
            ex.runId?.let { id ->
                Text(
                    // 灰色斜体加下划线:和回答融在一起,又看得出能点
                    stringResource(R.string.chat_view_process), Modifier.clip(MikaShapes.Pill).clickable(role = Role.Button) { openRun(id) }.padding(horizontal = 4.dp, vertical = 4.dp),
                    style = DoneText.copy(fontStyle = FontStyle.Italic, textDecoration = TextDecoration.Underline), color = c.ink3,
                )
            }
        }
        Reveal(open && ex.steps.isNotEmpty(), reduceMotion) { StepLine(ex.steps, ex.stepActions, live = false, paused = false) }
    }
}

/** 点开的内容:平时展开收起带动画,关了动画时直接出现、消失。 */
@Composable
private fun Reveal(visible: Boolean, reduceMotion: Boolean, content: @Composable () -> Unit) {
    if (reduceMotion) {
        if (visible) content()
    } else {
        AnimatedVisibility(visible, enter = expandVertically() + fadeIn(), exit = shrinkVertically() + fadeOut()) { content() }
    }
}

// ---------- 状态与结果 ----------

@StringRes
fun takeoverReasonLabel(reason: String): Int? = when (reason) {
    "captcha" -> R.string.takeover_reason_captcha
    "login" -> R.string.takeover_reason_login
    "access_blocked" -> R.string.takeover_reason_access_blocked
    "payment" -> R.string.takeover_reason_payment
    "decision" -> R.string.takeover_reason_decision
    else -> null
}

/** 一问一答此刻的状态:要你做的事是一张白卡([NeedCard]),结果直接排在背景上。 */
@Composable
private fun StatusCard(
    status: ExchangeStatus, stage: Takeover.Stage, vm: ChatViewModel, runId: String?,
    loadSource: suspend (String) -> EvidenceSource?, openSource: (String?, String?) -> Unit,
    /** 回答的长按菜单认这一条用的(见 [MessageArea])。 */
    key: String,
    /** WOOWTECH fork: 重試 on woowtechbot's error card and stop line (the last turn only, see botUiRetryable). */
    onRetry: (() -> Unit)? = null,
) {
    val botUi = botUiEnabled(LocalContext.current)
    when (status) {
        ExchangeStatus.Working -> Unit
        ExchangeStatus.WaitingUnlock -> NeedCard(stringResource(R.string.chat_wait_unlock), stringResource(R.string.chat_unlock_body))
        is ExchangeStatus.NeedsTakeover -> {
            val label = takeoverReasonLabel(status.reason)
            val title = if (label != null) stringResource(R.string.takeover_title_reason, stringResource(label)) else stringResource(R.string.takeover_title)
            val handedOver = stage == Takeover.Stage.HandedOver
            val text = if (handedOver) stringResource(R.string.takeover_handed_over_hint) else status.message
            // 付款的商品、金额、地址单独成行:这张卡片就是付款前的确认
            val body = listOfNotNull(text, StatusCopy.paymentLines(status.item, status.amount, status.address)).joinToString("\n")
            NeedCard(title, body, footer = { TextLink(stringResource(R.string.action_cancel_task), vm::cancel) }) {
                if (handedOver) {
                    CardButton(stringResource(R.string.action_finished_myself), onClick = vm::finishedMyself)
                    CardButton(stringResource(R.string.action_hand_back), primary = true, onClick = vm::handBack)
                } else {
                    CardButton(stringResource(R.string.action_skip), onClick = vm::skip)
                    CardButton(stringResource(R.string.action_take_over), primary = true, onClick = vm::takeOver)
                }
            }
        }
        is ExchangeStatus.NeedsInput -> {
            val options = status.options.orEmpty()
            val note = stringResource(R.string.no_answer_note, TaskService.INPUT_TIMEOUT_MINUTES)
            val cancel = stringResource(R.string.action_cancel_task)
            NeedCard(
                stringResource(R.string.input_title), stringResource(R.string.chat_input_body, status.prompt, note),
                // WOOWTECH fork: 有选项时也能取消任务(上游这时没有取消,输入栏也没有停止,只能回答或等超时);
                // 和接管卡一样放在最下面一行小字,不和选项混在一起
                footer = if (options.isEmpty()) null else ({ TextLink(cancel, vm::cancel) }),
                options = if (options.isEmpty()) null else ({
                    options.forEach { o ->
                        if (botUi) BotUiQuestionButton(o, primary = false, Modifier.fillMaxWidth()) { vm.answer(o) }
                        else MikaButton(o, { vm.answer(o) }, Modifier.fillMaxWidth(), kind = ButtonKind.Tonal, size = ButtonSize.Medium, wrapLabel = true)
                    }
                }),
                buttons = if (options.isEmpty()) ({ CardButton(cancel, onClick = vm::cancel) }) else null,
            )
        }
        // 只有花钱的操作要你同意,每次只同意这一次
        is ExchangeStatus.NeedsConfirmation -> NeedCard(status.title, status.body + "\n" + ConfirmationCopy.NOTE) {
            CardButton(stringResource(R.string.chat_refuse), onClick = { vm.decline(status.key) })
            CardButton(stringResource(R.string.chat_allow_once), primary = true, onClick = { vm.approve(status.key) })
        }
        is ExchangeStatus.Paused -> NeedCard(stringResource(if (status.resumable) R.string.chat_paused else R.string.chat_waiting_for_you), status.why) {
            CardButton(stringResource(R.string.action_cancel_task), onClick = vm::cancel)
            if (status.resumable) CardButton(stringResource(R.string.chat_continue), primary = true, onClick = vm::resume)
        }
        // 排队等开始:轮到时自动开始,点继续不能插队,只给取消
        is ExchangeStatus.Queued -> NeedCard(stringResource(R.string.chat_queued), status.why, attention = false) {
            CardButton(stringResource(R.string.action_cancel_task), onClick = vm::cancel)
        }
        // 长按整块回答弹菜单;复制、引用的只是回答的字,不带上面的提示和下面的来源
        is ExchangeStatus.Done -> Box(if (botUi) Modifier else Modifier.padding(bottom = 12.dp)) {
            AnswerArea(key, status.answer, answerFrame()) {
                Column {
                    status.unverifiedLine?.let { line ->
                        Row(Modifier.padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                            Box(Modifier.size(18.dp).background(MikaTheme.colors.warnSoft, CircleShape), contentAlignment = Alignment.Center) {
                                Icon(MikaIcons.Exclaim, null, Modifier.size(11.dp), tint = MikaTheme.colors.warn)
                            }
                            Text(line, style = MikaType.Caption, fontWeight = FontWeight.SemiBold, color = MikaTheme.colors.ink2)
                        }
                    }
                    MarkdownText(status.answer, answerText().copy(color = MikaTheme.colors.ink))
                    // 来源:旧记录里模型写的依据文字,或运行记录里代码记下的来源;都没有就不显示
                    if (status.evidence != null || runId != null) SourceChip(status.evidence, runId, loadSource, openSource)
                }
            }
        }
        // WOOWTECH fork (spec §2.8): woowtechbot's error card, the error itself as its text, with 重試.
        is ExchangeStatus.Failed -> if (botUi) BotUiErrorCard(status.reason, onRetry) else Column(Modifier.fillMaxWidth().padding(start = 2.dp, end = 2.dp, bottom = 12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Box(Modifier.size(8.dp).background(MikaTheme.colors.bad, CircleShape))
                Text(stringResource(R.string.chat_not_done), style = MikaType.BodyStrong, color = MikaTheme.colors.ink)
            }
            Text(status.reason, Modifier.padding(top = 4.dp), style = CardBody, color = MikaTheme.colors.ink2)
        }
        // WOOWTECH fork (spec §2.10): woowtechbot's stop line: 已停止 in 13 secondary, then an outlined 重試 pill.
        is ExchangeStatus.Cancelled -> if (botUi) Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val c = MikaTheme.colors
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(stringResource(R.string.bot_ui_stopped), style = BotUiType.Body13, color = c.ink2)
                if (onRetry != null) BotUiOutlinePill(stringResource(R.string.bot_ui_retry), null, c.ink, c.hair.fade(.4f), onRetry)
            }
            if (status.summarizing) Text(StatusCopy.STOP_SUMMARIZING, style = BotUiType.Small12, color = c.ink3)
            status.summary?.let { summary ->
                AnswerArea(key, summary, answerFrame()) {
                    MarkdownText(summary, answerText().copy(color = c.ink))
                }
            }
        } else Column(Modifier.fillMaxWidth().padding(bottom = 10.dp)) {
            Text(stringResource(R.string.chat_stopped), Modifier.padding(start = 2.dp), style = MikaType.Body, color = MikaTheme.colors.ink2)
            if (status.summarizing) Text(
                StatusCopy.STOP_SUMMARIZING, Modifier.padding(start = 2.dp, top = 4.dp), style = MikaType.Caption, color = MikaTheme.colors.ink3,
            )
            status.summary?.let { summary ->
                Box(Modifier.padding(top = 8.dp)) {
                    AnswerArea(key, summary, Modifier.fillMaxWidth().answerSurface()) {
                        MarkdownText(summary, AnswerText.copy(color = MikaTheme.colors.ink))
                    }
                }
            }
        }
    }
}

/** 回答下面的「来源」小胶囊,只是入口;依据和截图在独立页面看。 */
@Composable
private fun SourceChip(text: String?, runId: String?, loadSource: suspend (String) -> EvidenceSource?, openSource: (String?, String?) -> Unit) {
    val source by produceState<EvidenceSource?>(null, runId) { value = runId?.let { loadSource(it) } }
    if (text == null && source?.items.isNullOrEmpty() && source?.screenshots.isNullOrEmpty()) return
    val c = MikaTheme.colors
    // WOOWTECH fork (spec §2.10): a `ui-pill` (28, a 40 % hairline on the panel colour, 13/500 secondary).
    if (botUiEnabled(LocalContext.current)) {
        BotUiPill(Modifier.padding(top = 10.dp), onClick = { openSource(runId, text) }, onClickLabel = stringResource(R.string.chat_view_source)) {
            Icon(MikaIcons.Link, null, Modifier.size(13.dp), tint = c.ink2)
            Text(sourceLabel(source), style = BotUiType.Medium13, color = c.ink2, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        return
    }
    Row(
        Modifier.padding(top = 12.dp).heightIn(min = 30.dp)
            .cardSurface(c, MikaShapes.Pill).clip(MikaShapes.Pill)
            .clickable(onClickLabel = stringResource(R.string.chat_view_source)) { openSource(runId, text) }
            .padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Icon(MikaIcons.Link, null, Modifier.size(15.dp), tint = c.ink2)
        Text(sourceLabel(source), style = PillText, color = c.ink2, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/**
 * 「需要你」卡片(要你处理、提问、确认、暂停、锁屏、被拦下):白卡,标题前一个橙色圆点,下面说明;
 * [options] 是一列可点的答案;按钮并排,次要的在左(浅色)、主要的在右(蓝色);[footer] 在最下面。
 */
@Composable
private fun NeedCard(
    title: String,
    body: String,
    footer: (@Composable () -> Unit)? = null,
    options: (@Composable () -> Unit)? = null,
    /** WOOWTECH fork: the card needs you (a 16 dp warning sign before the title); not while it only waits its turn. */
    attention: Boolean = true,
    buttons: (@Composable RowScope.() -> Unit)? = null,
) {
    val c = MikaTheme.colors
    // WOOWTECH fork (owner 2026-11-29, spec §2.10): woowtechbot's question card: at most 560 wide, 18 dp corners on the composer
    // colour with a 0.5 dp ring of 10 % ink, 16 at the sides, 12 above and 14 below; title 15/22/500, text 14/20 secondary 4 below
    // it; the buttons at the end as 32 dp pills, 8 apart, 12 below.
    if (botUiEnabled(LocalContext.current)) {
        val shape = RoundedCornerShape(18.dp)
        Column(
            Modifier.widthIn(max = 560.dp).fillMaxWidth().clip(shape).background(c.glass).border(0.5.dp, c.ink.fade(.1f), shape)
                .padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 14.dp).testTag("bot_ui_question_card"),
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (attention) Icon(MikaIcons.Warning, null, Modifier.padding(top = 3.dp).size(16.dp), tint = c.warn)
                Text(title, style = BotUiType.Title15, color = c.ink)
            }
            Text(body, Modifier.padding(top = 4.dp), style = BotUiType.Body14.copy(lineHeight = 20.sp), color = c.ink2)
            if (options != null) {
                Column(Modifier.padding(top = 12.dp).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) { options() }
            }
            if (buttons != null) {
                Row(
                    Modifier.padding(top = 12.dp).fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
                ) { buttons() }
            }
            footer?.let { Box(Modifier.padding(top = 10.dp).fillMaxWidth(), contentAlignment = Alignment.Center) { it() } }
        }
        return
    }
    MikaCard(Modifier.padding(top = 8.dp, bottom = 12.dp)) {
        Column(Modifier.padding(horizontal = 16.dp, vertical = 14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Box(Modifier.size(8.dp).background(c.warnSolid, CircleShape))
                Text(title, style = NeedTitle, color = c.ink)
            }
            Text(body, Modifier.padding(top = 6.dp), style = CardBody, color = c.ink2)
            if (options != null) {
                Column(Modifier.padding(top = 14.dp).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) { options() }
            }
            if (buttons != null) {
                Row(Modifier.padding(top = 14.dp).fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) { buttons() }
            }
            footer?.let { Box(Modifier.padding(top = 10.dp).fillMaxWidth(), contentAlignment = Alignment.Center) { it() } }
        }
    }
}

@Composable
private fun RowScope.CardButton(text: String, primary: Boolean = false, onClick: () -> Unit) {
    if (botUiEnabled(LocalContext.current)) {
        BotUiQuestionButton(text, primary, Modifier, onClick)
        return
    }
    MikaButton(
        text, onClick, Modifier.weight(1f),
        kind = if (primary) ButtonKind.Primary else ButtonKind.Tonal, size = ButtonSize.Medium,
        wrapLabel = true,
    )
}

/**
 * WOOWTECH fork: a question card's button: a pill at least 32 tall, 14/400; the main one is ink with the page colour's text,
 * the others 4 % ink with a 1 dp ring of 10 % ink.
 */
@Composable
private fun BotUiQuestionButton(text: String, primary: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val c = MikaTheme.colors
    Box(
        modifier.heightIn(min = 32.dp).clip(CircleShape).background(if (primary) c.ink else c.ink.fade(.04f))
            .then(if (primary) Modifier else Modifier.border(1.dp, c.ink.fade(.1f), CircleShape))
            .clickable(role = Role.Button, onClick = onClick).padding(horizontal = 14.dp, vertical = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(text, style = BotUiType.Button14, color = if (primary) c.bg else c.ink, textAlign = TextAlign.Center)
    }
}

@Composable
private fun TextLink(text: String, onClick: () -> Unit) {
    Text(text, Modifier.clip(MikaShapes.Pill).clickable(onClick = onClick).padding(4.dp), style = MikaType.Caption, color = MikaTheme.colors.ink3)
}

/** 导出到「下载/Mika」的文件:小卡片,名字、大小和存放处;点了能看的在 App 里打开([FileViewer]),其余交给系统里能打开它的 App。 */
@Composable
private fun FileCards(files: List<SharedFile>) {
    val context = LocalContext.current
    val c = MikaTheme.colors
    // WOOWTECH fork (spec §2.9): woowtechbot's file rows under the reply.
    if (botUiEnabled(context)) {
        BotUiFileRows(files) { openShared(context, it) }
        return
    }
    Column(Modifier.fillMaxWidth().padding(bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        for (f in files) {
            Row(
                Modifier.fillMaxWidth().cardSurface(c, MikaShapes.Card).clip(MikaShapes.Card)
                    .clickable(onClickLabel = stringResource(R.string.chat_open), role = Role.Button) { openShared(context, f) }
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(Modifier.size(36.dp).background(c.neutralSoft, FileTileShape), contentAlignment = Alignment.Center) {
                    Icon(MikaIcons.Doc, null, Modifier.size(20.dp), tint = c.ink)
                }
                Column(Modifier.weight(1f)) {
                    Text(f.name, style = FileName, color = c.ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(
                        "${ChatViewModel.sizeLabel(f.size)} · ${f.savedAs.substringBeforeLast('/')}",
                        style = FileMeta, color = c.ink3, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
                DirectionalIcon(MikaIcons.Chevron, null, Modifier.size(MikaSize.SmallIcon), tint = c.ink3)
            }
        }
    }
}

private fun openShared(context: Context, f: SharedFile) = FileViewer.open(context, Uri.parse(f.uri), f.name)

// ---------- 输入栏 ----------

/** 「＋」面板:关着、开着、正让给键盘(点了输入框:键盘升起来时面板跟着矮下去,键盘到位再关)。 */
private enum class Panel { Closed, Open, Yielding }

/**
 * 玻璃胶囊输入栏:左边「＋」,右边发送(没内容时灰);任务在跑时多一个停止,输入框的灰字提示插话会交给当前任务。
 * 「＋」点开的附件面板([attachPanel])在输入栏下面、占键盘那块位置,和键盘互换:开面板收键盘,
 * 再点「＋」(这时是 ×)或点输入框就收起面板、换成键盘;返回先收面板。待发的附件在输入栏上方一排([PendingTray])。
 */
@Composable
internal fun Composer(
    modifier: Modifier,
    text: String,
    onText: (String) -> Unit,
    mode: ComposerMode,
    hasHistory: Boolean,
    onSend: () -> Unit,
    onStop: () -> Unit,
    /** 沙箱就绪、没有任务在跑时才有「＋」;点开是这块面板。 */
    attachPanel: (@Composable () -> Unit)? = null,
    attachments: List<PendingAttachment> = emptyList(),
    importing: Boolean = false,
    rejected: List<String> = emptyList(),
    overLimit: Int = 0,
    onRemove: (String) -> Unit = {},
    onDismissRejected: () -> Unit = {},
    /** 要随下一句话发出去的引用;有时输入框上方一张小条,× 去掉。 */
    quote: QuoteMessage.Quote? = null,
    onRemoveQuote: () -> Unit = {},
    editRequest: Int = 0,
    /** 输入栏后面那层内容的画面;为 null 时输入栏不做模糊、用不透明底。 */
    backdrop: GlassBackdrop? = null,
    reduceMotion: Boolean = false,
    /** 按住说话从这里开会话;null 时输入框只能打字。 */
    voice: VoiceSource? = null,
    /** 说完的字;调用方把它接在已有的字后面,不自动发送。 */
    onVoiceText: (String) -> Unit = {},
    /** 「还不能语音输入」里的「去选」:到设置里选转文字。 */
    onPickSpeech: () -> Unit = {},
    /** 任务在跑时说的话交给谁:卡片顶上写「插话给『…』」。 */
    steerTarget: String? = null,
    /** 按着说话时为 true:对话内容跟着虚化。 */
    onVoiceHolding: (Boolean) -> Unit = {},
    /** WOOWTECH fork: the conversation's name for woowtechbot's placeholder 「傳訊息給 {名稱}」. */
    messageTo: String? = null,
    /** WOOWTECH fork: the conversation colour of the send button (the user bubble's colours). */
    sendColors: BotUiBubbleColors? = null,
    /** WOOWTECH fork: 模型 in the "+" menu. */
    botModels: (() -> Unit)? = null,
) {
    val c = MikaTheme.colors
    val botUi = botUiEnabled(LocalContext.current)
    var plusMenu by remember { mutableStateOf(false) }
    // woowtechbot's composer is solid from its bar's middle down and clear above it; the bar's middle in root coordinates.
    var composerTop by remember { mutableFloatStateOf(0f) }
    var barMiddle by remember { mutableFloatStateOf(Float.NaN) }
    val vh = rememberVoiceHold(voice, onVoiceText)
    val vState = voiceState(vh)
    val voiceHolding = vh?.holding == true
    LaunchedEffect(voiceHolding) { onVoiceHolding(voiceHolding) }
    var fieldFocused by remember { mutableStateOf(false) }
    // 底部从页面底色淡出到透明,输入栏是浮在上面的玻璃
    val fadeBrush = remember(c) { Brush.verticalGradient(0f to c.bg.copy(alpha = 0f), 0.6f to c.bg, 1f to c.bg) }
    val busy = mode == ComposerMode.Busy
    val density = LocalDensity.current
    val focus = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    val field = remember { FocusRequester() }
    val ime = WindowInsets.ime
    val nav = WindowInsets.navigationBars
    var panel by rememberSaveable { mutableStateOf(Panel.Closed) }
    LaunchedEffect(editRequest) {
        if (editRequest > 0) {
            panel = Panel.Closed
            field.requestFocus()
            keyboard?.show()
        }
    }
    // 面板和键盘一样高:记下见过的键盘高度(在导航栏之上的那段),没见过时用默认高度
    var keyboardPx by rememberSaveable { mutableIntStateOf(0) }
    LaunchedEffect(ime, nav, density) {
        snapshotFlow { ime.getBottom(density) - nav.getBottom(density) }.collect { if (it > keyboardPx) keyboardPx = it }
    }
    // 输入框聚焦时长按留给系统的选字、粘贴(悬浮、分体、实体键盘也一样);没聚焦时输入框上盖一层按住说话的手势
    val voiceGesture = vh != null && (!fieldFocused || voiceHolding)
    // 键盘从弹着到收起(返回键、键盘自己的收起键):输入框跟着失焦,又能按住说话。只看键盘的变化,实体键盘(从不弹出)不受影响
    LaunchedEffect(ime, density, vh != null) {
        if (vh == null) return@LaunchedEffect
        var wasUp = false
        snapshotFlow { ime.getBottom(density) > 0 }.collect { up ->
            if (wasUp && !up && fieldFocused) focus.clearFocus()
            wasUp = up
        }
    }
    // 输入框外面的字一变(说完填进来、点了示例),光标放到末尾,接着说或接着打都在后面
    var fieldValue by remember { mutableStateOf(TextFieldValue(text, TextRange(text.length))) }
    val shownValue = if (fieldValue.text == text) fieldValue else TextFieldValue(text, TextRange(text.length))
    val panelPx = with(density) {
        if (keyboardPx > 0) keyboardPx.coerceIn(PanelMin.roundToPx(), PanelMax.roundToPx()) else PanelDefault.roundToPx()
    }
    LaunchedEffect(attachPanel == null) { if (attachPanel == null) panel = Panel.Closed }
    BackHandler(enabled = panel == Panel.Open) { panel = Panel.Closed }
    // 让给键盘:等键盘升到差不多面板高(没有键盘弹出来时最多等一会儿)再关
    LaunchedEffect(panel, panelPx) {
        if (panel != Panel.Yielding) return@LaunchedEffect
        withTimeoutOrNull(YIELD_MS) {
            snapshotFlow { ime.getBottom(density) - nav.getBottom(density) }.first { it >= panelPx * 9 / 10 }
        }
        panel = Panel.Closed
    }
    val togglePanel: () -> Unit = {
        if (panel == Panel.Open) {
            panel = Panel.Yielding
            field.requestFocus()
            keyboard?.show()
        } else {
            focus.clearFocus()
            keyboard?.hide()
            panel = Panel.Open
        }
    }
    val turn by animateFloatAsState(if (panel == Panel.Open) 45f else 0f, if (reduceMotion) snap() else tween(200), label = "plus")
    Box(
        modifier.fillMaxWidth()
            .then(
                if (botUi) {
                    Modifier.onGloballyPositioned { composerTop = it.positionInRoot().y }.drawBehind {
                        val from = (barMiddle - composerTop).takeIf { !it.isNaN() }?.coerceIn(0f, size.height) ?: return@drawBehind
                        drawRect(c.bg, Offset(0f, from), Size(size.width, size.height - from))
                    }
                } else Modifier.background(fadeBrush),
            )
            .windowInsetsPadding(WindowInsets.navigationBars.union(WindowInsets.ime))
            // WOOWTECH fork (spec §2.11): woowtechbot's composer is 20 in from each side and 12 above the navigation bar.
            .padding(start = if (botUi) 20.dp else 12.dp, end = if (botUi) 20.dp else 12.dp, top = 10.dp, bottom = if (botUi) 12.dp else 6.dp),
        // WOOWTECH fork: the composer lines up with the 720 dp conversation column on a wide window.
        contentAlignment = Alignment.TopCenter,
    ) {
        Column(Modifier.widthIn(max = Adaptive.ContentMax).fillMaxWidth()) {
            quote?.let { QuoteChip(it, onRemoveQuote, Modifier.padding(bottom = 6.dp)) }
            if (attachments.isNotEmpty()) PendingTray(attachments, onRemove, Modifier.padding(bottom = 2.dp))
            if (importing || rejected.isNotEmpty() || overLimit > 0) {
                Column(Modifier.fillMaxWidth().padding(start = 4.dp, bottom = 6.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (importing) Text(AttachCopy.IMPORTING, style = MikaType.Caption, color = c.ink3)
                    if (rejected.isNotEmpty() || overLimit > 0) {
                        val why = listOfNotNull(
                            rejected.takeIf { it.isNotEmpty() }?.let { stringResource(R.string.chat_attach_rejected, it.joinToString(stringResource(R.string.list_sep))) },
                            overLimit.takeIf { it > 0 }?.let(AttachCopy::overLimit),
                        ).joinToString("\n")
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(why, Modifier.weight(1f), style = MikaType.Caption, color = c.warn)
                            TextLink(stringResource(R.string.ok_got_it), onDismissRejected)
                        }
                    }
                }
            }
            if (vh != null) {
                val title = if (busy && !steerTarget.isNullOrBlank()) stringResource(R.string.voice_steer_to, steerTarget)
                else stringResource(R.string.voice_listening)
                VoiceFloat(vh, vState, title, backdrop, reduceMotion)
            }
            Box(Modifier.fillMaxWidth()) {
            if (botUi) Row(
                Modifier.fillMaxWidth().onGloballyPositioned { barMiddle = it.positionInRoot().y + it.size.height / 2f },
                verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                // WOOWTECH fork (owner 2026-11-29, spec §2.11): woowtechbot's "+": 44 dp with a 1 dp composer ring, 5 % ink over the
                // page (12 % while pressed or open); its menu opens above it: photos and files (this app's attachment panel), model,
                // voice. While the panel is open it is × and closes the panel.
                Box {
                    val press = remember { MutableInteractionSource() }
                    val pressed by press.collectIsPressedAsState()
                    val panelOpen = panel == Panel.Open
                    val label = if (panelOpen) AttachCopy.CLOSE else AttachCopy.ADD
                    Box(
                        Modifier.size(44.dp).clip(CircleShape).background(c.ink.fade(if (pressed || panelOpen || plusMenu) .12f else .05f))
                            .border(1.dp, c.glassEdge, CircleShape)
                            .clickable(interactionSource = press, indication = null, enabled = !importing, onClickLabel = label, role = Role.Button) {
                                if (panelOpen) togglePanel() else plusMenu = !plusMenu
                            }
                            .testTag("composer-plus"),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(MikaIcons.Plus, label, Modifier.size(22.dp).graphicsLayer { rotationZ = turn }, tint = c.ink)
                    }
                    BotUiPopover(plusMenu, { plusMenu = false }, PopoverPlacement.AboveStart) {
                        if (attachPanel != null) BotUiPopoverItem(MikaIcons.Paperclip, stringResource(R.string.bot_ui_attach_files), onClick = { plusMenu = false; togglePanel() })
                        if (botModels != null) BotUiPopoverItem(MikaIcons.Spark, stringResource(R.string.settings_model), onClick = { plusMenu = false; botModels() })
                        BotUiPopoverItem(MikaIcons.Mic, stringResource(R.string.bot_ui_voice), onClick = { plusMenu = false; onPickSpeech() })
                    }
                }
                // The bar: at least 48 tall, 24 dp corners (fully round on one line), the composer colour with a 0.5 dp ring of 10 %
                // ink, 12 x 6 inside; no blur, no shadow on Midnight, the site's float shadow on Daylight.
                val barShape = RoundedCornerShape(24.dp)
                Row(
                    Modifier.weight(1f).keepsKeyboard().floatShadow(c, barShape).clip(barShape).background(c.glass)
                        .border(0.5.dp, c.ink.fade(.1f), barShape).heightIn(min = 48.dp).padding(horizontal = 12.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.Bottom,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    // The field: 15/24, 4 in, up to six lines; the placeholder names the conversation at the start, in the third
                    // ink. Holding the unfocused field still talks (the voice gesture lies over it, as before).
                    Box(Modifier.weight(1f).heightIn(min = 36.dp).padding(horizontal = 4.dp), contentAlignment = Alignment.CenterStart) {
                        val converting = vState is HoldToTalk.State.Converting
                        if (text.isEmpty() && !converting) Text(
                            if (messageTo.isNullOrBlank()) ChatCopy.placeholder(mode, hasHistory) else stringResource(R.string.bot_ui_message_to, messageTo),
                            style = ComposerText, color = c.ink3, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                        BasicTextField(
                            shownValue,
                            { v -> fieldValue = v; if (v.text != text) onText(v.text) },
                            Modifier.fillMaxWidth().padding(vertical = 4.dp).testTag("composer-field").focusRequester(field)
                                .alpha(if (converting) 0f else 1f)
                                .onFocusChanged {
                                    fieldFocused = it.isFocused
                                    if (it.isFocused && panel == Panel.Open) panel = Panel.Yielding
                                },
                            textStyle = ComposerText.copy(color = c.ink),
                            cursorBrush = SolidColor(c.accent),
                            maxLines = 6,
                        )
                        if (converting) VoiceConverting(Modifier.align(Alignment.CenterStart))
                        if (voiceGesture && vh != null) {
                            Box(Modifier.matchParentSize().holdToTalk(vh) { field.requestFocus(); keyboard?.show() })
                        }
                    }
                    // While a turn runs: stop, 32 dp with no fill, a small square in the secondary ink.
                    if (busy) Box(
                        Modifier.padding(bottom = 2.dp).size(32.dp).clip(CircleShape)
                            .clickable(onClickLabel = stringResource(R.string.chat_stop), role = Role.Button, onClick = onStop),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(MikaIcons.Stop, stringResource(R.string.chat_stop), Modifier.size(20.dp), tint = c.ink2)
                    }
                    // Voice: always there, a 36 dp ink circle with the page-coloured sound wave; it is this app's hold-to-talk
                    // (a tap says to hold). Without a speech engine it opens the speech settings and carries a 6 dp warning dot.
                    val holdHint = stringResource(R.string.voice_hold_to_talk)
                    val voiceLabel = if (vh != null) holdHint else stringResource(R.string.bot_ui_voice)
                    Box(Modifier.size(36.dp)) {
                        Box(
                            Modifier.matchParentSize().clip(CircleShape).background(c.ink)
                                .then(
                                    if (vh != null) Modifier.holdToTalk(vh) { vh.toast = holdHint }
                                    else Modifier.clickable(role = Role.Button, onClickLabel = voiceLabel, onClick = onPickSpeech),
                                )
                                .semantics {
                                    contentDescription = voiceLabel
                                    role = Role.Button
                                    // The hold gesture has no click semantics of its own. Expose the same hint as a
                                    // physical tap so screen-reader users can discover how to use the control.
                                    if (vh != null) onClick(label = voiceLabel) { vh.toast = holdHint; true }
                                }.testTag("composer-mic"),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(MikaIcons.AudioLines, null, Modifier.size(16.dp), tint = c.bg)
                        }
                        if (vh == null) Box(Modifier.align(Alignment.TopEnd).size(6.dp).background(c.warn, CircleShape))
                    }
                    // Send: only with something to send, 32 dp in the conversation colour with its ink, a 16 dp arrow.
                    if (AttachTray.canSend(text, attachments, importing)) {
                        val send = sendColors ?: BotUiBubblePalette[1]
                        Box(
                            Modifier.padding(bottom = 2.dp).size(32.dp).clip(CircleShape).background(Color(send.background))
                                .clickable(onClickLabel = stringResource(R.string.chat_send), role = Role.Button) { panel = Panel.Closed; onSend() }
                                .testTag("composer-send"),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(MikaIcons.Up, stringResource(R.string.chat_send), Modifier.size(16.dp), tint = Color(send.ink))
                        }
                    }
                }
            } else Row(verticalAlignment = Alignment.CenterVertically) {
            GlassBar(Modifier.weight(1f).keepsKeyboard(), backdrop, shape = MikaShapes.Pill) {
                if (attachPanel != null) {
                    val label = if (panel == Panel.Open) AttachCopy.CLOSE else AttachCopy.ADD
                    Box(
                        Modifier.size(MikaSize.IconButton).clip(CircleShape)
                            .clickable(enabled = !importing, onClickLabel = label, onClick = togglePanel),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(MikaIcons.Plus, label, Modifier.size(MikaSize.Icon).graphicsLayer { rotationZ = turn }, tint = c.ink)
                    }
                }
                Box(Modifier.weight(1f).padding(start = if (attachPanel != null) 2.dp else 12.dp, end = 4.dp, top = 6.dp, bottom = 6.dp)) {
                    val converting = vState is HoldToTalk.State.Converting
                    if (text.isEmpty() && !converting) {
                        if (vh != null) VoicePlaceholder(mode)
                        else Text(ChatCopy.placeholder(mode, hasHistory), style = MikaType.Body, color = c.ink3, maxLines = 1)
                    }
                    BasicTextField(
                        shownValue,
                        { v -> fieldValue = v; if (v.text != text) onText(v.text) },
                        Modifier.fillMaxWidth().testTag("composer-field").focusRequester(field)
                            .alpha(if (converting) 0f else 1f)
                            // 面板开着时点输入框:面板让给键盘
                            .onFocusChanged {
                                fieldFocused = it.isFocused
                                if (it.isFocused && panel == Panel.Open) panel = Panel.Yielding
                            },
                        textStyle = MikaType.Body.copy(color = c.ink),
                        cursorBrush = SolidColor(c.accent),
                        maxLines = 5,
                    )
                    // 服务商松开后在转:输入框里转圈,转好的字填进来
                    if (converting) VoiceConverting(Modifier.align(Alignment.CenterStart))
                    if (voiceGesture && vh != null) {
                        Box(Modifier.matchParentSize().holdToTalk(vh) { field.requestFocus(); keyboard?.show() })
                    }
                }
                val canSend = AttachTray.canSend(text, attachments, importing)
                // 键盘出来以后长按输入框留给系统选字;话筒按住才听,点一下只提示按住
                if (fieldFocused && vh != null) {
                    val hint = stringResource(R.string.voice_hold_to_talk)
                    Box(
                        Modifier.size(MikaSize.IconButton).testTag("composer-mic").holdToTalk(vh) { vh.toast = hint },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(MikaIcons.Mic, hint, Modifier.size(MikaSize.Icon), tint = c.ink)
                    }
                }
                // 任务在跑时停止一直在;写了字再多一个发送,发出去的话交给当前任务
                if (busy) {
                    Box(
                        Modifier.size(MikaSize.IconButton).background(c.ink, CircleShape).clip(CircleShape)
                            .clickable(onClickLabel = stringResource(R.string.chat_stop), onClick = onStop),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(MikaIcons.Stop, stringResource(R.string.chat_stop), Modifier.size(26.dp), tint = c.bg)
                    }
                }
                if (!busy || canSend) {
                    Box(
                        Modifier.size(MikaSize.IconButton)
                            .background(if (canSend) c.accent else c.greySoft, CircleShape)
                            .clip(CircleShape)
                            .clickable(enabled = canSend, onClickLabel = stringResource(R.string.chat_send)) { panel = Panel.Closed; onSend() },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(MikaIcons.Up, stringResource(R.string.chat_send), Modifier.size(20.dp), tint = if (canSend) c.onAccent else c.ink3)
                    }
                }
            }
            }
            if (vh != null) VoiceBarCover(vh, vState, reduceMotion, Modifier.matchParentSize())
            }
            if (vh != null) VoiceSheetHost(vh, onPickSpeech)
            if (panel != Panel.Closed && attachPanel != null) {
                // 键盘还在(刚开面板时正在收、让给键盘时正在升)的那一段从面板里扣掉:输入栏不跟着上下跳
                Box(
                    Modifier.fillMaxWidth().clipToBounds().layout { m, cons ->
                        val keyboardNow = (ime.getBottom(this) - nav.getBottom(this)).coerceAtLeast(0)
                        val shown = (panelPx - keyboardNow).coerceAtLeast(0)
                        val p = m.measure(Constraints.fixed(cons.maxWidth, panelPx))
                        layout(cons.maxWidth, shown) { p.place(0, 0) }
                    },
                ) {
                    Box(Modifier.fillMaxSize().padding(top = 4.dp)) { attachPanel() }
                }
            }
        }
    }
}

/** 面板高度:没见过键盘时的默认值,以及跟着键盘时的上下限。 */
private val PanelDefault = 320.dp
private val PanelMin = 280.dp
private val PanelMax = 420.dp
/** 让给键盘时最多等这么久(毫秒)。 */
private const val YIELD_MS = 700L
/** WOOWTECH fork: how long shared files wait for attaching to turn on before only the text goes in (BotShareInActivity). */
private const val SHARE_IN_ATTACH_WAIT_MS = 10_000L

/** 竖线的位置(从左边算起);步骤点、转圈的中心都在这条线上。 */
private val StepRail = 8.dp

private val FileTileShape = RoundedCornerShape(10.dp)
private val EmptyLead = TextStyle(fontSize = 15.sp, lineHeight = 21.sp, fontFamily = MikaType.font)
private val ExampleText = TextStyle(fontSize = 15.sp, lineHeight = 21.sp, fontFamily = MikaType.font)
private val BubbleText = TextStyle(fontSize = 15.5.sp, lineHeight = 22.5.sp, fontFamily = MikaType.font)
/** 回答:正文字号,行距放宽到 1.7。 */
private val AnswerText = TextStyle(fontSize = 15.5.sp, lineHeight = 26.sp, fontFamily = MikaType.font)
private val NowText = TextStyle(fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.Medium, fontFamily = MikaType.font)
private val ClockText = TextStyle(fontSize = 12.5.sp, lineHeight = 17.sp, fontFeatureSettings = "tnum", fontFamily = MikaType.font)
private val StepText = TextStyle(fontSize = 14.sp, lineHeight = 19.sp, fontFamily = MikaType.font)
private val StepCurrentText = TextStyle(fontSize = 14.sp, lineHeight = 19.sp, fontWeight = FontWeight.Medium, fontFamily = MikaType.font)
private val NoteText = TextStyle(fontSize = 12.5.sp, lineHeight = 17.sp, fontFamily = MikaType.font)
private val DoneText = TextStyle(fontSize = 13.sp, lineHeight = 18.sp, fontFamily = MikaType.font)
private val NeedTitle = TextStyle(fontSize = 15.sp, lineHeight = 21.sp, fontWeight = FontWeight.SemiBold, fontFamily = MikaType.font)
private val CardBody = TextStyle(fontSize = 14.sp, lineHeight = 21.5.sp, fontFamily = MikaType.font)
private val PillText = TextStyle(fontSize = 13.sp, lineHeight = 18.sp, fontFamily = MikaType.font)
private val FileName = TextStyle(fontSize = 14.5.sp, lineHeight = 20.sp, fontWeight = FontWeight.Medium, fontFamily = MikaType.font)
private val FileMeta = TextStyle(fontSize = 12.5.sp, lineHeight = 17.sp, fontFamily = MikaType.font)
/** WOOWTECH fork: woowtechbot's composer text, 15/24. */
private val ComposerText = TextStyle(fontSize = 15.sp, lineHeight = 24.sp, fontFamily = MikaType.font)
/** Scrolled after landing on the last item so a long last reply shows its end; the list stops at its end. */
private const val JUMP_TO_END_PX = 1_000_000f
