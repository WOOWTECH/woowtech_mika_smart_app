package com.wangzan101.mika.ui

import com.wangzan101.mika.i18n.AppLanguage
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.Modifier
import com.wangzan101.mika.ui.components.KeyboardDismissArea
import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.util.Log
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.produceState
import com.wangzan101.mika.confirm.ConfirmationNotifier
import com.wangzan101.mika.memory.MemoryRuntime
import androidx.compose.runtime.rememberCoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.lifecycle.compose.LifecycleStartEffect
import androidx.compose.ui.platform.LocalContext
import com.wangzan101.mika.cap.web.WebHandover
import com.wangzan101.mika.cap.web.WebSites
import com.wangzan101.mika.browser.UserBrowser
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.MikaApp
import com.wangzan101.mika.R
import com.wangzan101.mika.about.Diagnostics
import com.wangzan101.mika.about.DiagnosticsCollector
import com.wangzan101.mika.about.MikaLinks
import com.wangzan101.mika.chat.ConversationStore
import com.wangzan101.mika.record.RunStore
import com.wangzan101.mika.replay.FileRouteStore
import com.wangzan101.mika.task.TaskService
import com.wangzan101.mika.core.knowledge.GuideCatalog
import com.wangzan101.mika.settings.Prerequisites
import com.wangzan101.mika.settings.ProviderStore
import com.wangzan101.mika.settings.SystemStatusMonitor
import com.wangzan101.mika.cap.phone.PhoneServices
import com.wangzan101.mika.cap.phone.setup.DeveloperSettings
import com.wangzan101.mika.cap.phone.setup.PairingNotifier
import com.wangzan101.mika.core.shell.BuiltinShellStatus
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.theme.animationsOff
import com.wangzan101.mika.ui.theme.appearanceDark
import com.wangzan101.mika.ui.theme.systemBarsFor

/** Each delivery has its own identity, including repeated taps for the same conversation. */
internal class ConversationOpenRequest(val conversationId: String, val source: Intent)

internal class ConversationOpenRequests {
    var pending by mutableStateOf<ConversationOpenRequest?>(null)
        private set

    fun receive(intent: Intent) {
        intent.getStringExtra(MainActivity.EXTRA_OPEN_CONVERSATION)?.let {
            pending = ConversationOpenRequest(it, intent)
        }
    }

    fun restore(intent: Intent, saved: Bundle?) {
        if (saved?.containsKey(SAVED_PENDING) == true) {
            // A null saved value means consumed; do not replay the original launch intent.
            pending = saved.getString(SAVED_PENDING)?.let { ConversationOpenRequest(it, intent) }
            if (pending == null) intent.removeExtra(MainActivity.EXTRA_OPEN_CONVERSATION)
        } else receive(intent)
    }

    fun save(out: Bundle) = out.putString(SAVED_PENDING, pending?.conversationId)

    fun consumed(request: ConversationOpenRequest) {
        if (pending !== request) return // A later delivery must survive an older completion.
        if (request.source.getStringExtra(MainActivity.EXTRA_OPEN_CONVERSATION) == request.conversationId) {
            request.source.removeExtra(MainActivity.EXTRA_OPEN_CONVERSATION)
        }
        pending = null
    }

    private companion object { const val SAVED_PENDING = "pending_notification_conversation" }
}

class MainActivity : ComponentActivity() {
    private lateinit var monitor: SystemStatusMonitor
    private val conversationRequests = ConversationOpenRequests()

    private val notificationPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        // 用户选过「不再询问」时系统不再弹窗,只能去设置里打开
        if (!granted && !shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS)) openNotificationSettings()
        monitor.refresh()
    }

    // Also cover a brand default selected before the first Activity is attached.
    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(AppLanguage.wrap(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        conversationRequests.restore(intent, savedInstanceState)
        com.wangzan101.mika.woowbot.push.BotPushTapEntry.handle(this, intent)
        // A recreated history keeps its old launch intent; a launch after that arrives through onNewIntent.
        if (savedInstanceState == null) com.wangzan101.mika.woowbot.BotResumeEntry.handle(this, intent)
        monitor = SystemStatusMonitor(this, PhoneServices.of(this).shellControl)
        val store = ProviderStore.get(this)
        setContent {
            // 外观按设置来,改了当场换;系统栏图标的深浅跟着界面
            val dark = appearanceDark()
            LaunchedEffect(dark) { systemBarsFor(dark) }
            MikaTheme(dark = dark, reduceMotion = animationsOff(this)) {
                // 在输入框外面点一下或拖动就收起键盘,全 App 统一
                KeyboardDismissArea(Modifier.fillMaxSize()) {
                    MikaRoot(store, monitor, ::perform, conversationRequests.pending, conversationRequests::consumed)
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        conversationRequests.receive(intent)
        com.wangzan101.mika.woowbot.push.BotPushTapEntry.handle(this, intent)
        com.wangzan101.mika.woowbot.BotResumeEntry.handle(this, intent)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        conversationRequests.save(outState)
        super.onSaveInstanceState(outState)
    }

    override fun onStart() {
        super.onStart()
        monitor.start()
        // 每次打开都悄悄查一次新版本(两分钟内连着打开的只查一次),失败不吭声
        (application as MikaApp).updates.autoCheckInBackground()
        // 电脑连接开着、服务却不在(被系统停过、从后台没能起来):界面在前台时补起来
        (application as MikaApp).mcp.ensureRunning()
    }

    override fun onResume() {
        super.onResume()
        com.wangzan101.mika.woowbot.push.BotPushTapEntry.handle(this, null)
        monitor.refresh()
    }

    override fun onStop() {
        monitor.stop()
        super.onStop()
    }

    private val phone get() = PhoneServices.of(this)

    private fun perform(fix: Fix) {
        when (fix) {
            Fix.OpenAccessibility -> open(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            Fix.OpenAppInfo -> open(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
            Fix.AllowNotifications -> {
                val needsGrant = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                    checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                if (needsGrant) notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS) else openNotificationSettings()
            }
            Fix.OpenAttentionChannel -> openChannelSettings(TaskService.CHANNEL_ATTENTION)
            Fix.OpenResultChannel -> openChannelSettings(TaskService.CHANNEL_RESULT)
            Fix.OpenProgressChannel -> openChannelSettings(TaskService.CHANNEL_PROGRESS)
            Fix.OpenPairingChannel -> openChannelSettings(PairingNotifier.ensureChannel(this).id)
            Fix.AddModel -> Unit // 设置页自己处理
            // 换页由 MikaRoot 处理
            Fix.OpenPhoneSetup, Fix.RepairPhoneHelper -> Unit
            Fix.RetryPhoneHelper -> phone.pairing.scope.launch {
                phone.sharedShell.reconnect()
                phone.shellControl.retry()
            }
            Fix.UnpairPhoneHelper -> phone.pairing.scope.launch { phone.recovery.unpair() }
            Fix.OpenAboutPhone -> openFirst(DeveloperSettings.aboutPhone())
            Fix.OpenDeveloperOptions -> openFirst(DeveloperSettings.developerOptionsPage())
            Fix.OpenUsbDebugging -> openFirst(DeveloperSettings.usbDebuggingPage())
            Fix.OpenWirelessDebugging -> openFirst(DeveloperSettings.wirelessDebuggingPage())
            Fix.OpenWifi -> openFirst(DeveloperSettings.wifiPage())
        }
    }

    private fun appNotificationSettings() =
        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName)

    private fun openNotificationSettings() = open(appNotificationSettings())

    /** 直接打开某个通知频道的设置页;系统没有这个页面时退回应用通知总页。 */
    private fun openChannelSettings(channelId: String) {
        val channelPage = Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
            .putExtra(Settings.EXTRA_APP_PACKAGE, packageName).putExtra(Settings.EXTRA_CHANNEL_ID, channelId)
        firstThatStarts(listOf(channelPage, appNotificationSettings())) { intent ->
            if (intent.resolveActivity(packageManager) == null) false
            else try { startActivity(intent); true } catch (e: ActivityNotFoundException) { false }
        }
    }

    /** 依次试,第一个能打开的就用:各家设置页不一定都认同一个入口。 */
    private fun openFirst(intents: List<Intent>) {
        val hit = intents.firstOrNull { it.resolveActivity(packageManager) != null } ?: intents.last()
        open(hit)
    }

    private fun open(intent: Intent) {
        try {
            startActivity(intent)
        } catch (e: ActivityNotFoundException) {
            Log.w(TAG, "no activity for ${intent.action}", e)
        }
    }

    companion object {
        const val EXTRA_OPEN_CONVERSATION = "open_conversation"
        private const val TAG = "MikaMain"
    }
}

/** 用系统浏览器打开外部链接(GitHub、X 等);没有浏览器时提示一句。 */
internal fun openInBrowser(context: Context, url: String) {
    try {
        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE))
    } catch (e: ActivityNotFoundException) {
        Toast.makeText(context, AboutCopy.NO_BROWSER, Toast.LENGTH_SHORT).show()
    }
}

/** 依次试 [candidates],第一个 [start] 成功的就停;都不行返回 false。系统设置页各家不一定都有,靠这个退回通用页。 */
internal fun <T> firstThatStarts(candidates: List<T>, start: (T) -> Boolean): Boolean = candidates.any(start)

/**
 * 页面切换:对话页是根,侧栏和设置等入口把页面压进 [NavStack],返回键和页面上的返回按钮都走 [NavStack.back]。
 * 各页面只通过回调进出,不知道彼此。
 */
@Composable
private fun MikaRoot(store: ProviderStore, monitor: SystemStatusMonitor, activityFix: (Fix) -> Unit,
    requestedConversation: ConversationOpenRequest?, onConversationOpened: (ConversationOpenRequest) -> Unit) {
    val nav = rememberNavStack()
    // 从设置页「重新配对」进来时先回到配对一步
    var setupRepair by rememberSaveable { mutableStateOf(false) }
    // 首次上手正在走哪一步;为空时不在上手流程里。配置模型页从哪儿来就回哪儿去
    var onboarding by rememberSaveable { mutableStateOf<OnboardingStep?>(null) }
    val onFix: (Fix) -> Unit = { fix ->
        when (fix) {
            Fix.AddModel -> nav.push(Route.Models)
            Fix.OpenPhoneSetup, Fix.RepairPhoneHelper -> {
                setupRepair = fix == Fix.RepairPhoneHelper
                nav.push(Route.PhoneSetup)
            }
            else -> activityFix(fix)
        }
    }
    var runId by rememberSaveable { mutableStateOf<String?>(null) }
    var sourceRunId by rememberSaveable { mutableStateOf<String?>(null) }
    var sourceLegacyText by rememberSaveable { mutableStateOf<String?>(null) }
    // WOOWTECH fork (owner 2026-11-29): the bot panel's 技能 row opens the memory page on its Skills segment.
    var memorySegment by rememberSaveable { mutableStateOf<Segment?>(null) }
    val status by monitor.status.collectAsState()
    val roles by store.roles.collectAsState()
    val hasMain = roles.main != null
    val check = Prerequisites.check(status, hasMain)
    val context = LocalContext.current
    val app = context.applicationContext as MikaApp
    // 查到的新版本:侧栏、设置首页、关于页的红点都看它
    val updateState by app.updates.state.collectAsState()
    var conversationOpenRevision by rememberSaveable { mutableIntStateOf(0) }
    val chatUi by app.chat.ui.collectAsState()
    LaunchedEffect(requestedConversation, chatUi.composer) {
        if (requestedConversation != null) {
            app.chat.openConversation(requestedConversation.conversationId)
            // Serial mode can reject a switch while another conversation is busy.
            // Keep the request until the target is actually selected.
            if (app.chat.ui.value.conversationId != requestedConversation.conversationId) return@LaunchedEffect
            nav.reset()
            conversationOpenRevision++
            onConversationOpened(requestedConversation)
        }
    }
    // WOOWTECH fork (owner 2026-12-25): a share sent to this device's Mika lands on the chat, where ChatScreen takes it into
    // the composer. First-run onboarding is not interrupted; the share waits for the chat.
    if (BuildConfig.WOOWTECHBOT_ENABLED) {
        val sharedToMika by com.wangzan101.mika.woowbot.BotShareInbox.forMika.collectAsState()
        LaunchedEffect(sharedToMika?.id) { if (sharedToMika != null && onboarding == null) nav.reset() }
    }
    val release = remember { Build.VERSION.RELEASE }
    // 结果卡片上点了「看看」:打开待确认分段
    val memoryRuntime = remember { MemoryRuntime.of(context) }
    val phoneSetup = remember { PhoneServices.of(context).setupPrompt }
    val openMemory by memoryRuntime.openRequest.collectAsState()
    LaunchedEffect(openMemory) { if (openMemory != null) nav.push(Route.Memory) }
    // 第一次打开:欢迎 → 配置模型 → 手机操作;配过模型的跳过前两步,手机操作已就绪或看过引导的跳过最后一步
    val onboardingState = remember { OnboardingState(context) }
    // WOOWTECH fork (model onboarding 12/27): 「稍后设定」(对话里的小卡跟着它变),和存了的 woowtechbot 服务(当场看,存了就不再逼设定模型)
    var setupDeferred by remember { mutableStateOf(onboardingState.setupDeferred()) }
    val botRegistry = remember { if (BuildConfig.WOOWTECHBOT_ENABLED) com.wangzan101.mika.woowbot.BotServices.registry(context) else null }
    val botServicesNow = botRegistry?.state?.collectAsState()?.value?.services?.isNotEmpty() == true
    // 「连接 AI」第 1 页选的路;从对话打开的(做完回对话,按钮写「开始对话」)还是从设置打开的(做完回模型页,写「完成」)
    var connectEntry by rememberSaveable { mutableStateOf<ConnectEntry?>(null) }
    var connectFromChat by rememberSaveable { mutableStateOf(true) }
    // 审查修正 12/27: 「连接 AI」这一串页面是从对话或设置打开的(不是首次上手)。首次上手时按系统返回离开,onboarding 会一直
    // 留着 Welcome／Model(只有 goOnboarding 改它),不能拿它判断;也不能顺手清成 null:LaunchedEffect(Unit) 靠它在转屏后不重跑上手
    var connectOpenedLater by rememberSaveable { mutableStateOf(false) }
    // 审查修正 12/27: 「连接 AI」只给 woowtech 品牌(owner 决定 (c)8 只涵盖渥屋这条线);Apporo、上游照旧用原本的欢迎页和配置模型页
    val connectFlow = BuildConfig.WOOWTECHBOT_ENABLED
    fun deferSetup() {
        onboardingState.markSetupDeferred()
        setupDeferred = true
    }
    fun onboardingInputs() = Onboarding.Inputs(
        hasMainModel = store.roles.value.main != null,
        modelSetupDone = onboardingState.modelSetupDone(),
        phoneNeeded = status.builtinShell != BuiltinShellStatus.Running && status.sdkInt >= Prerequisites.MIN_SDK,
        phoneGuideSeen = phoneSetup.guideSeen(),
        botServicesSaved = BuildConfig.WOOWTECHBOT_ENABLED &&
            com.wangzan101.mika.woowbot.BotServices.registry(context).state.value.services.isNotEmpty(),
        setupDeferred = setupDeferred,
    )
    fun goOnboarding(step: OnboardingStep?) {
        onboarding = step
        connectOpenedLater = false
        when (step) {
            // 上手的每一步都直接放在对话页上面一层,做完回到对话页
            OnboardingStep.Welcome -> nav.show(Route.Welcome)
            OnboardingStep.Model -> nav.show(Route.ModelSetup)
            OnboardingStep.Phone -> { setupRepair = false; nav.show(Route.PhoneSetup) }
            null -> nav.reset()
        }
    }
    LaunchedEffect(Unit) {
        if (onboarding == null) Onboarding.start(onboardingInputs())?.let(::goOnboarding)
    }
    // WOOWTECH fork (model onboarding 12/27): 在「连接 AI」点「我已经有 woowtechbot 服务」、存好服务回来:不再逼设定模型
    LaunchedEffect(botServicesNow) {
        // 只在上手页还开着时(按返回离开过上手流程的,onboarding 还留着值,不能事后又跳页)
        val onboardingPage = nav.current == Route.Welcome || nav.current == Route.ModelSetup
        if (botServicesNow && onboardingPage && !connectOpenedLater &&
            (onboarding == OnboardingStep.Welcome || onboarding == OnboardingStep.Model)) {
            goOnboarding(Onboarding.afterBotService(onboardingInputs()))
        }
    }
    /** 「连接 AI」做完或稍后设定(不是首次上手时):退掉这一串页面,回到打开它的那一页。 */
    fun leaveConnect() {
        while (nav.current == Route.ModelSetup || nav.current == Route.Welcome) if (!nav.back()) break
        connectOpenedLater = false
    }
    fun openConnect(fromChat: Boolean) {
        connectEntry = null
        connectFromChat = fromChat
        connectOpenedLater = true
        nav.push(Route.Welcome)
    }
    val phoneSetupNeeded by phoneSetup.needed.collectAsState()
    // 页面有自己的返回处理时(设置页里的子页、侧栏)由它们先接;这里只管退回上一页
    BackHandler(enabled = nav.canGoBack) { nav.back() }
    val back: () -> Unit = { nav.back() }
    // 聊天页离开组合树时保留列表位置和输入内容，返回设置页等子页面后原样恢复。
    val screenStates = rememberSaveableStateHolder()
    val issueUrl = remember {
        MikaLinks.issueUrl(
            MikaLinks.Device(
                Build.MANUFACTURER, Build.MODEL, Build.VERSION.RELEASE, Build.VERSION.SDK_INT,
                BuildConfig.VERSION_NAME, BuildConfig.GIT_HASH,
            ),
        )
    }
    // WOOWTECH fork (owner 2026-11-29, chat-settings-alignment-spec §3): settings is woowtechbot's sheet over the page it was
    // opened from, and so are the pages opened from it (models, memory, licenses …); About is the site's dialog. Other brands
    // keep one full page at a time.
    val botUi = botUiEnabled(context)
    val aboutDialog = botUi && nav.current == Route.About
    val shown = if (aboutDialog) nav.stack.dropLast(1) else nav.stack
    val settingsFrom = if (botUi) shown.indexOf(Route.Settings) else -1
    // Preserve a subpage while another route is on top, but reopen settings at its beginning after closing it.
    LaunchedEffect(settingsFrom) { if (settingsFrom < 0) screenStates.removeState(Route.Settings.name) }
    // Phone setup also opens from the chat's repair prompt. Keep onboarding full-screen.
    val sheetFrom = if (settingsFrom < 0 && botUi && shown.size > 1 && shown.last() == Route.PhoneSetup &&
        onboarding != OnboardingStep.Phone) shown.lastIndex else settingsFrom
    val sheetRoute = if (sheetFrom > 0 && shown.drop(sheetFrom).all { it in SettingsSheetRoutes }) shown.last() else null
    val baseRoute = if (sheetRoute != null) shown[sheetFrom - 1] else shown.last()
    val phoneSheetCleanup = remember { arrayOfNulls<() -> Unit>(1) }

    @Composable
    fun page(route: Route) {
        when (route) {
            Route.PhoneSetup -> PhoneSetupScreen(status, setupRepair, onFix, onboarding = onboarding == OnboardingStep.Phone,
                onCleanupReady = { phoneSheetCleanup[0] = it }) {
                phoneSetup.markGuideSeen()
                if (onboarding == OnboardingStep.Phone) goOnboarding(null) else nav.back()
            }
            // WOOWTECH fork (model onboarding 12/27, settings-audit-20261227 §5.3): 「连接 AI」。首次上手是第一步;
            // 之后从对话的「连接 AI」、设置 › 模型的「更换 AI」也开这一页(不在上手流程里,做完回到打开它的那一页)
            // 其他品牌(Apporo、上游)照旧:原本的欢迎页,点「开始」进配置模型
            Route.Welcome -> if (!connectFlow) ClassicWelcomeScreen { goOnboarding(OnboardingStep.Model) } else ConnectLook(botUi) {
                val inOnboarding = Onboarding.inStep(onboarding, OnboardingStep.Welcome, connectOpenedLater)
                WelcomeScreen(
                    onboarding = inOnboarding,
                    onChoose = { entry ->
                        connectEntry = entry
                        if (inOnboarding) goOnboarding(OnboardingStep.Model) else nav.push(Route.ModelSetup)
                    },
                    onBotService = if (BuildConfig.WOOWTECHBOT_ENABLED) ({
                        context.startActivity(com.wangzan101.mika.woowbot.BotServicesActivity.intent(context)
                            .putExtra(com.wangzan101.mika.woowbot.BotServicesActivity.EXTRA_ADD, true))
                    }) else null,
                    onLater = { if (inOnboarding) { deferSetup(); goOnboarding(null) } else leaveConnect() },
                    onBack = if (inOnboarding) null else back,
                )
            }
            Route.ModelSetup -> if (!connectFlow) {
                // 其他品牌(Apporo、上游)照旧,和 7beac37b 一样
                val inOnboarding = onboarding == OnboardingStep.Model
                ModelSetupScreen(
                    store, onboarding = inOnboarding,
                    onBack = { if (inOnboarding) goOnboarding(OnboardingStep.Welcome) else nav.back() },
                    onDone = {
                        if (inOnboarding) {
                            onboardingState.markModelSetupDone()
                            goOnboarding(Onboarding.next(OnboardingStep.Model, onboardingInputs()))
                        } else nav.back()
                    },
                )
            } else ConnectLook(botUi) {
                val inOnboarding = Onboarding.inStep(onboarding, OnboardingStep.Model, connectOpenedLater)
                val doneLabel = when {
                    inOnboarding -> if (Onboarding.modelStepStartsChat(onboardingInputs())) ConnectCopy.START_CHAT else ModelSetupCopy.NEXT
                    connectFromChat -> ConnectCopy.START_CHAT
                    else -> ConnectCopy.DONE
                }
                ModelSetupScreen(
                    store, onboarding = true,
                    onBack = { if (inOnboarding) goOnboarding(OnboardingStep.Welcome) else nav.back() },
                    onDone = {
                        if (inOnboarding) {
                            onboardingState.markModelSetupDone()
                            setupDeferred = false
                            goOnboarding(Onboarding.next(OnboardingStep.Model, onboardingInputs()))
                        } else {
                            onboardingState.markModelSetupDone()
                            setupDeferred = false
                            leaveConnect()
                        }
                    },
                    connect = ConnectOptions(
                        entry = connectEntry, doneLabel = doneLabel, showDots = inOnboarding,
                        onLater = { if (inOnboarding) { deferSetup(); goOnboarding(null) } else leaveConnect() },
                    ),
                )
            }
            Route.Chat -> screenStates.SaveableStateProvider(Route.Chat.name) {
                // 对话页重新看得见(回到前台、从别的页面回来):补上别处存进来的轮次,接上别处开始的任务
                LifecycleStartEffect(Unit) {
                    app.chat.refresh()
                    onStopOrDispose {}
                }
                ChatWithDrawer(
                    vm = app.chat,
                    check = check,
                    reduceMotion = MikaTheme.reduceMotion,
                    conversations = { ConversationStore.shared(context).list() },
                    conversationChanges = ConversationStore.shared(context).changes,
                    conversationTitle = { ConversationStore.shared(context).title(it) },
                    onPlans = { nav.pushFromDrawer(Route.Plans) },
                    onMemory = { nav.pushFromDrawer(Route.Memory) },
                    onMcpServers = { nav.pushFromDrawer(Route.McpServers) },
                    onComputerAccess = { nav.pushFromDrawer(Route.ComputerAccess) },
                    onSettings = { nav.pushFromDrawer(Route.Settings) },
                    onBrowser = { nav.pushFromDrawer(Route.Browser) },
                    onScreens = { nav.pushFromDrawer(Route.Screens) },
                    onAbout = { nav.pushFromDrawer(Route.About) },
                    updateAvailable = AboutCopy.drawerDot(updateState),
                    reopen = nav.reopenDrawer,
                    onReopened = nav::drawerReopened,
                    externalOpenRevision = conversationOpenRevision,
                    onBotServices = { context.startActivity(com.wangzan101.mika.woowbot.BotServicesActivity.intent(context)) },
                    onBotAddService = { context.startActivity(com.wangzan101.mika.woowbot.BotServicesActivity.intent(context).putExtra(com.wangzan101.mika.woowbot.BotServicesActivity.EXTRA_ADD, true)) },
                    onBotNotifications = { context.startActivity(Intent(context, com.wangzan101.mika.woowbot.push.BotPushSettingsActivity::class.java)) },
                    onBotModels = { nav.pushFromDrawer(Route.Models) },
                    onBotSkills = { memorySegment = Segment.Skills; nav.pushFromDrawer(Route.Memory) },
                    onBotWebLogins = { nav.pushFromDrawer(Route.WebLogins) },
                ) { openDrawer ->
                    ChatScreen(
                        vm = app.chat,
                        check = check,
                        frames = app.taskState.frames,
                        webOpen = app.tasks.webScreenOpen,
                        reduceMotion = MikaTheme.reduceMotion,
                        onOpenDrawer = openDrawer,
                        openSettings = { nav.push(Route.Settings) },
                        // WOOWTECH fork (model onboarding 12/27): 缺 AI 时直接开「连接 AI」,不经过设定首页;稍后设定的人输入列上方有小卡
                        openConnect = if (connectFlow) ({ openConnect(fromChat = true) }) else null,
                        connectNudge = connectFlow && ConnectFlow.showNudge(hasMain, botServicesNow, setupDeferred),
                        openRun = { runId = it; nav.push(Route.Run) },
                        phoneSetupNeeded = phoneSetupNeeded && status.builtinShell != BuiltinShellStatus.Running,
                        openPhoneSetup = { onFix(Fix.OpenPhoneSetup) },
                        loadSource = { id ->
                            withContext(Dispatchers.IO) { evidenceSource(RunStore(context).events(id)) { ConfirmationNotifier.appLabel(context, it) } }
                        },
                        openSource = { id, legacy ->
                            sourceRunId = id
                            sourceLegacyText = legacy
                            nav.push(Route.Source)
                        },
                        voice = app.voice,
                        openSpeechModel = { nav.push(Route.SpeechModel) },
                    )
                }
            }
            Route.Settings -> screenStates.SaveableStateProvider(Route.Settings.name) {
                val autonomous by app.approvals.autonomous.collectAsState()
                SettingsScreen(store, status, release, onFix, onBack = back, onOpenMemory = { nav.push(Route.Memory) },
                    onOpenModels = { nav.push(Route.Models) },
                    autonomous = autonomous, onAutonomous = app.approvalControl::setAutonomous,
                    updateVersion = updateState.update?.version, onOpenAbout = { nav.push(Route.About) },
                    mcpServers = app.mcpServers,
                    // WOOWTECH fork: woowtechbot's 說明 section, with About as its dialog (spec §3.5).
                    help = if (botUi) ({
                        BotUiHelpSection(
                            updateState, BuildConfig.VERSION_NAME, BuildConfig.GIT_HASH, BuildConfig.BETA, issueUrl,
                            onCheck = app.updates::checkInBackground, onOpenUrl = { openInBrowser(context, it) },
                            onOpenLicense = { nav.push(Route.License) },
                            diagnostics = { Diagnostics.render(DiagnosticsCollector.collect(context, status)) },
                        )
                    }) else null)
            }
            Route.Models -> ModelsScreen(
                store, onBack = back, onOpenSpeech = { nav.push(Route.SpeechModel) }, onOpenUsage = { nav.push(Route.Usage) },
                onChangeAi = if (connectFlow) ({ openConnect(fromChat = false) }) else null,
            )
            Route.Usage -> UsageScreen(app.usage, store.providers, onBack = back)
            Route.SpeechModel -> SpeechModelScreen(store, onBack = back)
            Route.About -> AboutScreen(
                versionName = BuildConfig.VERSION_NAME, build = BuildConfig.GIT_HASH, beta = BuildConfig.BETA,
                update = updateState,
                issueUrl = issueUrl,
                onCheck = app.updates::checkInBackground,
                onOpenUrl = { openInBrowser(context, it) },
                onOpenLicense = { nav.push(Route.License) },
                onBack = back,
                diagnostics = {
                    Diagnostics.render(DiagnosticsCollector.collect(context, status))
                },
            )
            Route.License -> LicensesScreen(onBack = back)
            Route.McpServers -> McpServersScreen(app.mcpServers, onBack = back)
            Route.ComputerAccess -> McpScreen(app.mcp, onBack = back)
            // WOOWTECH fork (owner 2026-11-29): the bot panel's 網站登入 opens the sign-ins page itself; back returns to the chat.
            Route.WebLogins -> {
                val sites by remember { WebSites.registry(context) }.entries.collectAsState()
                WebSitesScreen(
                    WebSitesState(
                        sites = sites,
                        onOpenLogin = { WebHandover.showLogin(context, it) },
                        onLogout = { WebSites.login(context).logout(it) },
                        onLogoutAll = { WebSites.logoutAll(context) },
                    ),
                    onBack = back,
                )
            }
            Route.Browser -> BrowserScreen(remember { UserBrowser.of(context) }, onBack = back)
            Route.Memory -> {
                val registry = remember { WebSites.registry(context) }
                val sites by registry.entries.collectAsState()
                val webSites = WebSitesState(
                    sites = sites,
                    onOpenLogin = { WebHandover.showLogin(context, it) },
                    onLogout = { WebSites.login(context).logout(it) },
                    onLogoutAll = { WebSites.logoutAll(context) },
                )
                val routeStore = remember { FileRouteStore.shared(context) }
                var routeCount by remember { mutableStateOf<Int?>(null) }
                // 第一次取记忆要读盘解密,放到后台线程;页面的协程跟着这一屏走
                val vmScope = rememberCoroutineScope()
                LaunchedEffect(Unit) { routeCount = withContext(Dispatchers.IO) { runCatching { routeStore.count() }.getOrNull() } }
                val vm by produceState<MemoryViewModel?>(null) {
                    value = withContext(Dispatchers.IO) {
                        val bundled = GuideCatalog.loadBundled()
                        MemoryViewModel(
                            memoryRuntime.store(), memoryRuntime.settings(), memoryRuntime.skills(),
                            vmScope, memoryRuntime.file().brokenNotice,
                            wipe = { memoryRuntime.scope.launch(Dispatchers.IO) { memoryRuntime.wipeAll() } },
                            onForgotten = { id -> memoryRuntime.scope.launch(Dispatchers.IO) { memoryRuntime.stripMemory(setOf(id)) } },
                            runnableScripts = bundled.runnableScripts(),
                            appDrafts = memoryRuntime.appKnowledge(),
                            builtinSkillNames = bundled.items.map { it.name }.toSet(),
                        )
                    }
                }
                vm?.let { m ->
                    // 从结果卡片的「看看」进来:直接看待确认分段。WOOWTECH fork(和 iOS 对齐,owner 2026-11-28):新学的技能草稿在「待确认」,
                    // 上游打开的「技能」只有收下了的技能,看不到这份草稿
                    LaunchedEffect(m) { if (memoryRuntime.openRequest.value != null) m.select(Segment.Pending) }
                    LaunchedEffect(m) { memorySegment?.let { m.select(it); memorySegment = null } }
                    MemoryDataScreen(
                        m, webSites, routeCount,
                        onClearRoutes = {
                            vmScope.launch { routeCount = withContext(Dispatchers.IO) { routeStore.clear(); routeStore.count() } }
                        },
                        onBack = { memoryRuntime.requestOpen(null); nav.back() },
                    )
                }
            }
            Route.Run -> {
                val id = runId
                val vm = remember(id) { id?.let { RunTimelineViewModel(
                        RunStore(context), it, resolveMemory = app.chat::usedMemoryTexts,
                        alive = { run -> app.taskState.runs.value.any { r -> r.runId.value == run } },
                    ) } }
                if (vm != null) RunTimelineScreen(vm, back) else LaunchedEffect(Unit) { nav.back() }
            }
            Route.Source -> {
                val vm = remember(sourceRunId, sourceLegacyText) {
                    SourceViewModel(RunStore(context), sourceRunId, sourceLegacyText) { ConfirmationNotifier.appLabel(context, it) }
                }
                SourceScreen(vm, back)
            }
            Route.Plans -> PlansScreen(context, onBack = back, onOpenConversation = {
                app.chat.openConversation(it)
                nav.reset()
            })
            Route.Screens -> ScreensScreen(app.taskState, onBack = back, onOpenConversation = {
                app.chat.openConversation(it)
                nav.reset()
            })
        }
    }

    Box(Modifier.fillMaxSize().then(if (sheetRoute != null) Modifier.clearAndSetSemantics {} else Modifier)) { page(baseRoute) }
    if (sheetRoute != null) {
        BotUiSettingsSheet(
            backLabel = settingsRouteLabel(shown.getOrNull(shown.lastIndex - 1)),
            canPop = sheetRoute != Route.Settings,
            onPop = { if (sheetRoute == Route.PhoneSetup) phoneSheetCleanup[0]?.invoke(); nav.back() },
            onDismissed = { while (nav.stack.size > sheetFrom && nav.back()) { } },
            onBeforeDismiss = { if (sheetRoute == Route.PhoneSetup) phoneSheetCleanup[0]?.invoke() },
        ) { page(sheetRoute) }
    }
    if (aboutDialog) BotUiAboutDialog(
        BuildConfig.VERSION_NAME, BuildConfig.GIT_HASH, BuildConfig.BETA,
        onOpenUrl = { openInBrowser(context, it) },
        onOpenLicense = { nav.push(Route.License) },
        onDismiss = { nav.back() },
    )
}

/** WOOWTECH fork: the routes shown inside the settings sheet when they are opened from settings. */
private val SettingsSheetRoutes = setOf(Route.Settings, Route.Models, Route.SpeechModel, Route.Usage, Route.Memory, Route.About, Route.License, Route.PhoneSetup)

/** The name of the page a sheet page goes back to ("‹ 設定", "‹ 模型" …). */
@Composable
private fun settingsRouteLabel(route: Route?): String = stringResource(
    when (route) {
        Route.Chat -> R.string.bot_ui_panel_conversations
        Route.Models -> R.string.settings_model
        Route.Memory -> R.string.settings_memory_data
        Route.About -> R.string.settings_about
        else -> R.string.settings_title
    },
)
