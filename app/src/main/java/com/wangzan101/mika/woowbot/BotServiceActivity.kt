package com.wangzan101.mika.woowbot

import android.app.AlertDialog
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.net.http.SslError
import android.os.Bundle
import android.webkit.*
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import com.wangzan101.mika.chat.BotUiProfile
import com.wangzan101.mika.ui.BotUiAvatar
import com.wangzan101.mika.ui.BotUiRoundButton
import androidx.compose.ui.unit.sp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.wangzan101.mika.ui.BotUiCard
import com.wangzan101.mika.ui.BotUiCardDivider
import com.wangzan101.mika.ui.BotUiPillButton
import com.wangzan101.mika.ui.BotUiSettingsRow
import com.wangzan101.mika.ui.BotUiSheet
import com.wangzan101.mika.ui.NoDialogDim
import com.wangzan101.mika.ui.components.MikaDialog
import com.wangzan101.mika.ui.theme.MikaIcons
import com.wangzan101.mika.ui.theme.appearanceDark
import com.wangzan101.mika.ui.theme.systemBarsFor
import com.wangzan101.mika.woowbot.push.BotPushSettingsActivity
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.webkit.WebViewFeature
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewCompat
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import com.wangzan101.mika.i18n.AppLanguage
import com.wangzan101.mika.ui.theme.MikaTheme
import kotlinx.coroutines.*
import java.io.ByteArrayInputStream
import kotlin.coroutines.resume

/** Hosts an isolated website profile; optional native actions are scoped to its selected visible page. */
class BotServiceActivity : ComponentActivity() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var webView: WebView? = null
    private val fullscreen by lazy { BotWebFullscreen(window.decorView as android.view.ViewGroup) }
    private val destroyed = java.util.Collections.newSetFromMap(java.util.WeakHashMap<WebView, Boolean>())
    private val owners = java.util.WeakHashMap<WebView, BotService>()
    private val shareBridges = java.util.WeakHashMap<WebView, BotWebShareBridge>()
    private val shareAdmission = java.util.WeakHashMap<WebView, Boolean>()
    private var activeService: BotService? = null
    private var locationSystemRequestId: Long? = null
    private val locationPermissionLauncher = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        val id = locationSystemRequestId
        locationSystemRequestId = null
        if (id != null) locationPermissions.systemResult(id, granted)
    }
    private val locationPermissions: BotWebGeolocationAndroid by lazy { BotWebGeolocationAndroid(this,
        current = { view, service, generation ->
            !isFinishing && !isDestroyed && lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED) &&
                webView === view && selectedService == service.id && activeService?.profileName == service.profileName &&
                current(service) && pageStarts == generation && service.policy.allows(view.url.orEmpty()) &&
                !filePickerInFlight && shareBridges[view]?.hasHandoff != true
        },
        launchCoarsePermission = { id ->
            check(locationSystemRequestId == null)
            locationSystemRequestId = id
            try { locationPermissionLauncher.launch(android.Manifest.permission.ACCESS_COARSE_LOCATION) }
            catch (failure: Exception) { locationSystemRequestId = null; throw failure }
        },
    ) }
    private val mediaPermissionLauncher: ActivityResultLauncher<Array<String>> = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        mediaPermissions.systemResult()
    }
    private val mediaPermissions: BotWebMediaPermissions by lazy { BotWebMediaPermissions(this,
        current = { view, service, generation ->
            !isFinishing && !isDestroyed && lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
                webView === view && selectedService == service.id &&
                activeService?.profileName == service.profileName && current(service) &&
                pageStarts == generation && service.policy.allows(view.url.orEmpty()) &&
                !filePickerInFlight && shareBridges[view]?.hasHandoff != true
        },
        launch = { permissions -> mediaPermissionLauncher.launch(permissions) },
        diagnostics = { view, service, generation ->
            "notFinishing=${!isFinishing} notDestroyed=${!isDestroyed} " +
                "resumed=${lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)} " +
                "sameView=${webView === view} selectedMatches=${selectedService == service.id} " +
                "profileMatches=${activeService?.profileName == service.profileName} " +
                "serviceCurrent=${current(service)} sameGeneration=${pageStarts == generation} " +
                "originAllowed=${service.policy.allows(view.url.orEmpty())}"
        },
    ) }
    private var fileCallback: ValueCallback<Array<Uri>>? = null
    private var fileOwner: String? = null
    private var fileView: WebView? = null
    private var fileGeneration = -1
    private var filePickerInFlight = false
    private var fileMediaWarning: AlertDialog? = null
    /** The download shown above the page: running, saved or failed (owner 2026-11-28: every file type downloads). */
    private var download by mutableStateOf<DownloadState?>(null)
    private var downloadJob: Job? = null
    /** A download from another site waits for the user's yes. */
    private var foreignDownload by mutableStateOf<ForeignDownload?>(null)
    private var sessionHints: Job? = null
    private var status by mutableStateOf<Int?>(null)
    /**
     * The main frame of the shown page failed to load: the woowtechbot-style error page covers it until a retry, or until a
     * later main-frame document finishes without a failure ([mainFrameFailures]). Set and cleared through [showLoadError] and
     * [clearLoadError] only.
     */
    private var loadError by mutableStateOf<BotServiceLoadError?>(null)
    private val mainFrameFailures = BotMainFrameFailures()
    /** Profiles whose parked page failed (or was left on the error page): switching back to it loads it again once. */
    private val parkedFailures = mutableSetOf<String>()
    private var initialPairing: Pair<String, String>? = null
    private val pairedViews = java.util.Collections.newSetFromMap(java.util.WeakHashMap<WebView, Boolean>())
    private var loading by mutableStateOf(false)
    private var reload by mutableIntStateOf(0)
    private var confirmLogout by mutableStateOf(false)
    private var confirmRemove by mutableStateOf(false)
    private class PendingExternal(val service: BotService, val view: WebView, val generation: Int, val url: String)
    private var pendingExternal by mutableStateOf<PendingExternal?>(null)
    private var integrated by mutableStateOf(false)
    /**
     * Owner 2026-11-27: no connecting screen and no bare bar with the address while a service opens; a transition page covers
     * them. Opening or switching to a service lands on its bot list ([landOnList]): the phone website always starts on the
     * selected bot's chat with its list closed, so the list is opened once with the site's own button. A push target, a reload
     * and a recreated activity keep the page the website shows.
     */
    private var revealed by mutableStateOf(false)
    private var landOnList = true
    private var transitionText by mutableIntStateOf(R.string.bot_services_opening_list)
    private var transition by mutableIntStateOf(0)
    /** Main-frame page starts in the shown web view; a transition only reads pages started after [transitionFrom]. */
    private var pageStarts = 0
    private var transitionFrom = 0
    private var finishedAt = 0L
    private var touchedAt = 0L
    private var darkAppearance = false
    private var choosing by mutableStateOf(false)
    private var managing by mutableStateOf(false)
    private var pairingSetup by mutableStateOf(false)
    private var selectedService by mutableStateOf<String?>(null)
    private val parked = LinkedHashMap<String, WebView>()
    private class DownloadState(val name: String, val written: Long = 0, val total: Long? = null, val saved: Uri? = null,
                                val type: String? = null, val error: Int? = null, val errorArg: String? = null)
    private class ForeignDownload(val service: BotService, val url: String, val disposition: String?, val type: String?, val name: String, val host: String)

    private val filePicker = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        filePickerInFlight = false
        val callback = fileCallback
        fileCallback = null
        val valid = result.resultCode == RESULT_OK && webView != null && webView === fileView &&
            pageStarts == fileGeneration && selectedService == activeService?.id && activeService?.profileName == fileOwner &&
            activeService?.let { current(it) } == true && activeService?.policy?.allows(webView?.url.orEmpty()) == true
        val uris = if (valid) WebChromeClient.FileChooserParams.parseResult(result.resultCode, result.data)
            ?.filter { it.scheme == "content" }?.take(16)?.toTypedArray() else null
        callback?.onReceiveValue(uris)
        fileOwner = null
        fileView = null
        fileGeneration = -1
    }
    override fun attachBaseContext(newBase: Context) = super.attachBaseContext(AppLanguage.wrap(newBase))
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        selectedService = intent.getStringExtra(EXTRA_SERVICE)
        val hadPairingTicket = intent.hasExtra(EXTRA_PAIR_TICKET)
        val pairingUrl = BotWebPairingHandoff.take(intent.getStringExtra(EXTRA_PAIR_TICKET), selectedService)
        if (hadPairingTicket && pairingUrl == null) status = R.string.bot_web_pair_lost
        initialPairing = pairingUrl?.let { url -> selectedService?.let { id -> id to url } }
        intent.removeExtra(EXTRA_PAIR_TICKET)
        // Reopening the app returns to the page the user left (BotResumeEntry): the website shows its last bot, and in the
        // same process the saved page itself.
        val resuming = intent.getBooleanExtra(EXTRA_RESUME, false)
        landOnList = savedInstanceState == null && !resuming && !intent.hasExtra(EXTRA_BOT) && !intent.hasExtra(EXTRA_THREAD)
        if (resuming) transitionText = R.string.bot_services_resuming
        else if (!landOnList) transitionText = R.string.bot_services_opening_chat
        managing = intent.getBooleanExtra(EXTRA_MANAGE, false)
        if (BuildConfig.BOT_VIEWPORT_DIAGNOSTICS) android.util.Log.i("BotRouteQA", "activityCreate restored=" + (savedInstanceState != null))
        if (!BuildConfig.WOOWTECHBOT_ENABLED) { finish(); return }
        // Copies of shared files past their time (BotShareInStore.sweep) go even when no new share comes.
        val shareInRoot = BotShareInProvider.root(applicationContext)
        cleanupScope.launch { runCatching { BotShareInStore(shareInRoot).sweep() } }
        setContent {
            val dark = appearanceDark()
            SideEffect { darkAppearance = dark; systemBarsFor(dark) }
            MikaTheme(dark = dark) {
                LaunchedEffect(dark) { webView?.let(::applyAppearance) }
                val registry = remember { runCatching { BotServices.registry(this) }.getOrNull() }
                if (registry == null) BotUnavailableScreen(R.string.bot_services_storage_error) { finish() }
                else ServiceContent(registry)
            }
        }
    }

    @OptIn(ExperimentalMaterial3Api::class)
    @Composable
    private fun ServiceContent(registry: BotServiceRegistry) {
        val state by registry.state.collectAsState()
        val service = state.services.find { it.id == selectedService }
        LaunchedEffect(state, revealed, choosing, managing, pairingSetup, confirmLogout, confirmRemove,
            pendingExternal, foreignDownload) {
            webView?.let(::refreshShareAdmission)
        }
        LaunchedEffect(state, pendingExternal) {
            pendingExternal?.let { if (!validExternal(it)) pendingExternal = null }
        }
        val isolated = remember { BotServices.supportsIsolation() }
        LaunchedEffect(registry) { runCatching { BotServices.cleanRetired(registry) } }
        if (service == null) {
            BotUnavailableScreen(status ?: R.string.bot_services_missing) {
                startActivity(BotServicesActivity.intent(this)); finish()
            }
            return
        }
        BackHandler {
            if (!fullscreen.back()) {
                val view = webView
                if (revealed && view != null && view !in pairedViews && !BotWebSessions.hasPairingHistory(view) && view.canGoBack()) {
                    // Same-document Back does not necessarily produce onPageStarted.
                    shareBridges[view]?.historyNavigation()
                    clearLoadError()
                    view.goBack()
                } else finish()
            }
        }
        // While the transition page is up the page is asked every 0.2 s what it shows (structure only). It goes when the bot list
        // is open, or the page is a sign-in page or not a woowtechbot workspace, or after 20 s. For 2.5 s after that the list is
        // opened again if the website closes it by itself (until the first touch). After a sign-in page, or a workspace still
        // starting or connecting at 20 s, the list is still opened once, when the workspace appears.
        LaunchedEffect(service.profileName, transition) {
            // A newer transition (switch, reload) replaces this one; an answer that arrives after that changes nothing.
            val round = transition
            val started = System.currentTimeMillis()
            var openSeen = 0
            var emptySince = 0L
            var settleFrom = 0L
            var last: String? = null
            while (!revealed || landOnList) {
                delay(if (!revealed || settleFrom != 0L) 200L else 1_000L)
                if (transition != round) break
                if (!lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) continue
                val now = System.currentTimeMillis()
                if (settleFrom != 0L && (touchedAt > settleFrom || now - settleFrom > 2_500L)) { landOnList = false; break }
                if (status != null || loadError != null || now - started > 600_000L) { landOnList = false; revealed = true; break }
                if (!revealed && now - started > 20_000L) { revealed = true; if (last != "boot" && last != "connecting") landOnList = false }
                val view = webView ?: continue
                if (pageStarts <= transitionFrom) continue
                applyAppearance(view)
                val shown = evaluate(view, BotWorkspaceList.script(this@BotServiceActivity, open = landOnList))
                if (transition != round) break
                if (shown != null) last = shown
                if (shown != "app") emptySince = 0L
                if (BuildConfig.BOT_VIEWPORT_DIAGNOSTICS) android.util.Log.i("BotRouteQA", "transition shown=$shown ms=" + (now - started) +
                    " list=$landOnList revealed=$revealed integrated=$integrated")
                when (shown) {
                    "form" -> revealed = true
                    "none" -> if (finishedAt != 0L && now - finishedAt > 4_000L) { landOnList = false; revealed = true }
                    // The app without bots in its list and without its loading screen (an onboarding page, say) shows after 5 s.
                    "app" -> if (emptySince == 0L) emptySince = now
                        else if (now - emptySince > 5_000L) { landOnList = false; revealed = true }
                    "wide", "closed" -> { landOnList = false; revealed = true }
                    "opening" -> openSeen = 0
                    "open" -> if (!landOnList) revealed = true
                        else if (++openSeen >= 2 && settleFrom == 0L) { revealed = true; settleFrom = now }
                }
            }
        }
        // A site that is not a woowtechbot workspace keeps a bar of its own, in the app's style: services, name, more.
        // Without a page (unsupported device, disconnected service) there is nothing to wait for, so the bar shows at once.
        // The error page keeps the bar, so the services list and the menu stay one tap away.
        val chrome = (revealed || !isolated || !service.enabled) && (!integrated || loadError != null)
        Scaffold(containerColor = MikaTheme.colors.bg, topBar = {
            if (chrome) Row(Modifier.fillMaxWidth().statusBarsPadding().height(64.dp).padding(horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically) {
                BotUiRoundButton(MikaIcons.WorkspaceSwitch, stringResource(R.string.bot_services_switch)) { choosing = true }
                Column(Modifier.weight(1f).padding(horizontal = 8.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(service.name, color = MikaTheme.colors.ink, fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(service.origin, color = MikaTheme.colors.ink3, fontSize = 12.sp, lineHeight = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                BotUiRoundButton(MikaIcons.More, stringResource(R.string.bot_services_more)) { managing = true }
            }
        }) { padding ->
            Column(Modifier.fillMaxSize().padding(padding).imePadding()) {
                status?.let { message ->
                    Row(Modifier.padding(horizontal = 12.dp)) {
                        Text(stringResource(message), Modifier.weight(1f), style = MaterialTheme.typography.bodySmall)
                        TextButton(onClick = { status = null; retry() }) { Text(stringResource(R.string.bot_services_retry)) }
                    }
                }
                download?.let { DownloadRow(it) }
                if (!isolated) Text(stringResource(R.string.bot_services_unsupported), Modifier.padding(16.dp))
                else if (!service.enabled) {
                    Text(stringResource(R.string.bot_services_disconnected), Modifier.padding(16.dp))
                    Button(onClick = {
                        startTransition(list = true, R.string.bot_services_opening_list)
                        clearLoadError()
                        runCatching { registry.setEnabled(service.id, true) }.onFailure { status = R.string.bot_services_action_error }
                    }, modifier = Modifier.padding(16.dp)) { Text(stringResource(R.string.bot_services_connect)) }
                } else {
                    if (loading && revealed) LinearProgressIndicator(Modifier.fillMaxWidth())
                    // Notes the first touch (without taking it) so the list is never reopened against the user.
                    Box(Modifier.fillMaxSize().pointerInput(Unit) {
                        awaitPointerEventScope {
                            while (true) {
                                if (awaitPointerEvent(PointerEventPass.Initial).type == PointerEventType.Press) touchedAt = System.currentTimeMillis()
                            }
                        }
                    }) {
                    key(service.profileName, reload) {
                        val view = remember(service.profileName, reload) {
                            // A parked page that failed is never shown as it was: it is loaded again (a renewed failure shows the
                            // error page, since it is the shown view by then). Opening a service lands on its list, which loads anyway.
                            val failedWhileParked = parkedFailures.remove(service.profileName)
                            runCatching {
                                parked.remove(service.profileName)?.also {
                                    // Another WebView is shown: its last start says nothing about this one's next failure.
                                    webView = it; activeService = service; mainFrameFailures.navigating(); it.onResume()
                                    refreshShareAdmission(it)
                                    if (landOnList) { transitionFrom = pageStarts; it.loadUrl(BotWebTarget.url(service)) }
                                    else { applyAppearance(it); if (failedWhileParked) reloadPage(it) }
                                }
                                    ?: createWebView(service)
                            }.getOrElse { showLoadError(BotServiceLoadErrors.of(BotLoadFailure.UNKNOWN, service.origin), null); null }
                        }
                        if (view != null) {
                            AndroidView(factory = { view.post { refreshShareAdmission(view) }; view }, modifier = Modifier.fillMaxSize())
                            // TalkBack must not reach the failed page under the error page.
                            val covered = loadError != null
                            SideEffect {
                                view.importantForAccessibility = if (covered) android.view.View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
                                    else android.view.View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
                            }
                            DisposableEffect(view) { onDispose {
                                pauseShare(view)
                                fullscreen.invalidate(view)
                                mediaPermissions.invalidate(view)
                                if (webView === view) locationPermissions.cancelPending()
                                cancelFileSelection(view)
                                if (current(service) && !isFinishing && !isDestroyed && !destroyed.contains(view) &&
                                    !mediaPermissions.hasGrantedMedia(view) && !locationPermissions.hasGrantedLocation(view)) {
                                    (view.parent as? android.view.ViewGroup)?.removeView(view)
                                    view.onPause()
                                    parked[service.profileName] = view
                                } else destroy(view)
                            } }
                        }
                    }
                    loadError?.let { error ->
                        ServiceErrorPage(error, onRetry = { retry() }, onUseLocal = { useLocalAssistant() }, onServices = { choosing = true })
                    }
                    ServiceTransitionOverlay(!revealed, service.name, stringResource(transitionText))
                    }
                }
            }
        }
        // Both sheets draw their own scrim and motion, so the dialog windows neither dim nor close themselves on Back.
        val sheetWindow = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false, dismissOnBackPress = false)
        if (choosing) Dialog(onDismissRequest = { choosing = false }, properties = sheetWindow) {
            NoDialogDim()
            val nativeServices = remember { runCatching { BotNativeStore(this@BotServiceActivity).visible().map { it.id to it.origin } } }
            BotServicesScreen(registry, onLocal = { choosing = false; finish() }, onOpen = { id ->
                choosing = false
                if (id != selectedService) {
                    webView?.let { pauseShare(it) }
                    webView?.let { fullscreen.invalidate(it) }
                    pendingExternal = null
                    if (loadError != null) parkedFailures += service.profileName
                    selectedService = id; intent = intent(this, id); integrated = false; status = null; clearLoadError()
                    startTransition(list = true, R.string.bot_services_opening_list)
                }
            }, onClose = { choosing = false }, selectedId = service.id, onManage = { id ->
                choosing = false
                if (id != selectedService) {
                    webView?.let { pauseShare(it) }
                    webView?.let { fullscreen.invalidate(it) }
                    pendingExternal = null
                    if (loadError != null) parkedFailures += service.profileName
                    selectedService = id; intent = intent(this, id); integrated = false; status = null; clearLoadError()
                    startTransition(list = true, R.string.bot_services_opening_list)
                }
                managing = true
            }, onNative = { choosing = false; startActivity(BotNativeActivity.recoveryIntent(this@BotServiceActivity)) },
                nativeServices = nativeServices.getOrDefault(emptyList()), nativeStorageError = nativeServices.isFailure,
                onPair = { id, url -> choosing = false; openPairing(this@BotServiceActivity, id, url); finish() },
                onScan = { result -> scanPairing(result) })
        }
        if (managing) Dialog(onDismissRequest = { managing = false }, properties = sheetWindow) {
            NoDialogDim()
            BotUiSheet(service.name, onDismissRequest = { managing = false }) {
                val c = MikaTheme.colors
                Text(service.origin, Modifier.padding(horizontal = 8.dp), color = c.ink2, fontSize = 13.sp, lineHeight = 18.sp)
                BotUiCard {
                    BotUiSettingsRow(title = stringResource(R.string.bot_services_scan_qr), icon = MikaIcons.Camera,
                        enabled = service.enabled, onClick = { managing = false; pairingSetup = true })
                    BotUiCardDivider()
                    BotUiSettingsRow(title = stringResource(R.string.bot_services_reload), icon = MikaIcons.Refresh, onClick = { managing = false; retry() })
                    BotUiCardDivider()
                    BotUiSettingsRow(title = stringResource(R.string.bot_services_share), icon = MikaIcons.Share, onClick = {
                        managing = false
                        runCatching { startActivity(BotShareOut.chooser(this@BotServiceActivity, Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, service.origin), getString(R.string.bot_services_share))) }
                    })
                    BotUiCardDivider()
                    BotUiSettingsRow(title = stringResource(R.string.bot_services_disconnect), icon = MikaIcons.Link,
                        onClick = { managing = false; registry.setEnabled(service.id, false); clearLoadError(); destroyWebView() })
                    BotUiCardDivider()
                    BotUiSettingsRow(title = stringResource(R.string.bot_services_logout), icon = MikaIcons.Lock, onClick = { managing = false; confirmLogout = true })
                    BotUiCardDivider()
                    BotUiSettingsRow(title = stringResource(R.string.bot_services_remove), icon = MikaIcons.Trash, destructive = true,
                        onClick = { managing = false; confirmRemove = true })
                }
            }
        }
        if (pairingSetup) WebSetupDialog(registry, null, onScan = { result -> scanPairing(result) },
            onDone = { pairingSetup = false }, onOpen = { pairingSetup = false; retry() },
            onPair = { id, url -> pairingSetup = false; openPairing(this, id, url); finish() }, existing = service)
        // Same dialog family as the rest of the app: popover surface, ink pill buttons, removal in red.
        if (confirmLogout || confirmRemove) MikaDialog(
            onDismissRequest = { confirmLogout = false; confirmRemove = false },
            title = { Text(stringResource(if (confirmRemove) R.string.bot_services_remove else R.string.bot_services_logout)) },
            text = { Text(stringResource(R.string.bot_services_logout_help)) },
            confirmButton = { TextButton(onClick = {
                val remove = confirmRemove
                confirmLogout = false; confirmRemove = false
                logout(registry, service, remove)
            }) { Text(stringResource(R.string.bot_services_confirm), color = if (confirmRemove) MikaTheme.colors.bad else Color.Unspecified) } },
            dismissButton = { TextButton(onClick = { confirmLogout = false; confirmRemove = false }) { Text(stringResource(R.string.bot_services_cancel)) } },
        )
        foreignDownload?.let { pending -> MikaDialog(onDismissRequest = { foreignDownload = null },
            title = { Text(stringResource(R.string.bot_services_download_foreign)) },
            text = { Text(pending.name + "\n" + pending.host) },
            confirmButton = { TextButton(onClick = {
                foreignDownload = null
                if (current(pending.service)) startHttpDownload(pending.service, pending.url, pending.disposition, pending.type, foreign = true)
            }) { Text(stringResource(R.string.bot_services_download_confirm)) } },
            dismissButton = { TextButton(onClick = { foreignDownload = null }) { Text(stringResource(R.string.bot_services_cancel)) } },
        ) }
        pendingExternal?.let { pending -> MikaDialog(onDismissRequest = {
            if (pendingExternal === pending) pendingExternal = null
        },
            title = { Text(stringResource(R.string.bot_services_external)) },
            text = { Text(runCatching { java.net.URI(pending.url).host }.getOrNull().orEmpty()) },
            confirmButton = { TextButton(onClick = { confirmExternal(pending) }) { Text(stringResource(R.string.bot_services_open)) } },
            dismissButton = { TextButton(onClick = {
                if (pendingExternal === pending) pendingExternal = null
            }) { Text(stringResource(R.string.bot_services_cancel)) } },
        ) }
    }

    /** Runs a fixed script on the service's own shown page; null when the page changed or went away meanwhile. */
    private suspend fun evaluate(view: WebView, script: String): String? {
        val owner = owners[view] ?: return null
        if (destroyed.contains(view) || !current(owner) || !owner.policy.allows(view.url.orEmpty())) return null
        val page = pageStarts
        val result = withTimeoutOrNull(2_000L) {
            suspendCancellableCoroutine<String> { done -> view.evaluateJavascript(script) { if (done.isActive) done.resume(it) } }
        }
        return result?.takeIf { webView === view && pageStarts == page }?.removeSurrounding("\"")
    }

    private fun startTransition(list: Boolean, text: Int) {
        landOnList = list; transitionText = text; transitionFrom = pageStarts; revealed = false; transition++
    }

    private fun applyAppearance(view: WebView) {
        val owner = owners[view] ?: return
        if (destroyed.contains(view) || !current(owner) || !owner.policy.allows(view.url.orEmpty())) return
        view.setBackgroundColor(if (darkAppearance) 0xff121212.toInt() else 0xfffcfcfc.toInt())
        val page = pageStarts
        view.evaluateJavascript(BotWorkspaceAppearance.script(this, darkAppearance)) { result ->
            if (webView === view && pageStarts == page) integrated = result == "true"
        }
        view.evaluateJavascript(BotWorkspaceDownloads.script(this), null)
    }

    /**
     * A download the page started: the service's own file, an object URL its page made, a data: URL, or (after the user
     * agrees) another site's https file. Only shortly after the user touched the page, as on iOS.
     */
    private fun onDownload(view: WebView, service: BotService, url: String, disposition: String?, type: String?) {
        if (!pageDownloadAllowed(System.currentTimeMillis(), touchedAt, assisted())) {
            download = DownloadState("", error = R.string.bot_services_download_not_tapped); return
        }
        if (downloadJob?.isActive == true) {
            download = DownloadState("", error = R.string.bot_services_download_busy); return
        }
        when {
            url.startsWith("blob:") ->
                if (blobOfService(url, service)) startBlobDownload(view, service, url, disposition, type)
                else download = DownloadState("", error = R.string.bot_services_download_unsupported)
            url.regionMatches(0, "data:", 0, 5, ignoreCase = true) -> startDataDownload(view, service, url, disposition)
            url.length <= BotOrigin.MAX_URL && service.policy.allows(url) -> startHttpDownload(service, url, disposition, type, foreign = false, view)
            url.length <= BotOrigin.MAX_URL && url.startsWith("https://") -> {
                val name = names(null, disposition, url, type).first
                foreignDownload = ForeignDownload(service, url, disposition, type, name, runCatching { java.net.URI(url).host }.getOrNull().orEmpty())
            }
            else -> download = DownloadState("", error = R.string.bot_services_download_unsupported)
        }
    }

    /** An accessibility service other than this app's own acts for the user (TalkBack, Switch Access, Voice Access…). */
    private fun assisted(): Boolean = runCatching {
        val manager = getSystemService(android.view.accessibility.AccessibilityManager::class.java)
        manager.isEnabled && (manager.isTouchExplorationEnabled ||
            manager.getEnabledAccessibilityServiceList(android.accessibilityservice.AccessibilityServiceInfo.FEEDBACK_ALL_MASK)
                .any { it.resolveInfo?.serviceInfo?.packageName != packageName })
    }.getOrDefault(false)

    /** A key press on the page (keyboard, D-pad) counts as the user's input, like a touch. */
    override fun dispatchKeyEvent(event: android.view.KeyEvent): Boolean {
        if (event.action == android.view.KeyEvent.ACTION_DOWN) touchedAt = System.currentTimeMillis()
        return super.dispatchKeyEvent(event)
    }

    private fun names(explicit: String?, disposition: String?, url: String?, type: String?) =
        BotDownloadNames.resolve(explicit, disposition, url, type, { BotDownloadStore.systemType(it) }, { BotDownloadStore.systemExtension(it) })

    private fun startHttpDownload(service: BotService, url: String, disposition: String?, type: String?, foreign: Boolean, view: WebView? = null) {
        val cookie = if (foreign) null else runCatching { webView?.let { WebViewCompat.getProfile(it).cookieManager.getCookie(url) } }.getOrNull()
        val first = names(null, disposition, url, type).first
        val page = pageStarts
        runDownload(first) { store, report ->
            // The page's own <a download="name"> wins, as in a browser.
            val anchor = view?.let { BotBlobReader(it, BotWorkspaceDownloads.script(this@BotServiceActivity)) { webView === it && pageStarts == page }.anchorName(url) }
            var saved: Pair<Uri, Pair<String, String>>? = null
            try {
                withContext(Dispatchers.IO) {
                    BotWebTransfers.download(service, url, cookie, foreign, open = { head ->
                        val (name, kind) = names(anchor, head.disposition ?: disposition, head.url, head.type ?: type)
                        val uri = store.create(name, kind)
                        saved = uri to (name to kind)
                        store.output(uri)
                    }, progress = { written, total -> report(written, total) }, active = { isActive })
                }
                saved ?: throw BotDownloadException(R.string.bot_services_download_failed)
            } catch (error: Throwable) {
                saved?.let { store.discard(it.first) }
                throw error
            }
        }
    }

    private fun startBlobDownload(view: WebView, service: BotService, url: String, disposition: String?, type: String?) {
        val page = pageStarts
        val reader = BotBlobReader(view, BotWorkspaceDownloads.script(this)) { webView === view && pageStarts == page && current(service) }
        runDownload(names(null, disposition, null, type).first) { store, report ->
            try {
                val info = reader.open(url)
                val (name, kind) = names(info.name.ifBlank { null }, disposition, null, info.type.ifBlank { null } ?: type)
                val uri = store.create(name, kind)
                try {
                    withContext(Dispatchers.IO) { store.output(uri) }.use { out -> reader.copy(info, out) { report(it, info.size) } }
                } catch (error: Throwable) { store.discard(uri); throw error }
                uri to (name to kind)
            } finally { reader.close() }
        }
    }

    private fun startDataDownload(view: WebView, service: BotService, url: String, disposition: String?) {
        val page = pageStarts
        runDownload(names(null, disposition, null, null).first) { store, report ->
            val anchor = BotBlobReader(view, BotWorkspaceDownloads.script(this@BotServiceActivity)) { webView === view && pageStarts == page && current(service) }
                .anchorName(url)
            val decoded = withContext(Dispatchers.Default) { BotDataUrl.decode(url) }
            val (name, kind) = names(anchor, disposition, null, decoded.type)
            val uri = store.create(name, kind)
            try {
                withContext(Dispatchers.IO) { store.output(uri).use { it.write(decoded.bytes) } }
                report(decoded.bytes.size.toLong(), decoded.bytes.size.toLong())
            } catch (error: Throwable) { store.discard(uri); throw error }
            uri to (name to kind)
        }
    }

    /** One download at a time; [work] returns the saved item, its name and type. */
    private fun runDownload(name: String, work: suspend kotlinx.coroutines.CoroutineScope.(BotDownloadStore, (Long, Long?) -> Unit) -> Pair<Uri, Pair<String, String>>) {
        val store = BotDownloadStore(this)
        download = DownloadState(name)
        downloadJob = scope.launch {
            var lastShown = 0L
            try {
                val (uri, named) = work(store) { written, total ->
                    val now = System.currentTimeMillis()
                    if (now - lastShown > 150 || written == total) {
                        lastShown = now
                        launch(Dispatchers.Main) { download = DownloadState(download?.name ?: name, written, total) }
                    }
                }
                val stored = withContext(Dispatchers.IO) { store.finish(uri, named.first) }
                download = DownloadState(stored, saved = uri, type = named.second)
            } catch (cancel: CancellationException) {
                download = null
                throw cancel
            } catch (error: BotDownloadException) {
                download = DownloadState(name, error = error.reason, errorArg = error.arg)
            } catch (_: Exception) {
                download = DownloadState(name, error = R.string.bot_services_download_failed)
            }
        }
    }

    private fun openDownload(state: DownloadState) {
        val uri = state.saved ?: return
        runCatching { startActivity(BotDownloadStore(this).openIntent(uri, state.type ?: "application/octet-stream")) }
            .onFailure { download = DownloadState(state.name, error = R.string.bot_services_download_no_app) }
    }

    @Composable
    private fun DownloadRow(state: DownloadState) {
        val running = state.saved == null && state.error == null
        Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                val text = when {
                    state.error != null -> if (state.errorArg != null) stringResource(state.error, state.errorArg) else stringResource(state.error)
                    state.saved != null -> stringResource(R.string.bot_services_download_saved, state.name)
                    state.total != null && state.total > 0 -> stringResource(R.string.bot_services_download_running, state.name) +
                        " " + (state.written * 100 / state.total).coerceIn(0, 100) + "%"
                    else -> stringResource(R.string.bot_services_download_running, state.name)
                }
                Text(text, Modifier.weight(1f), style = MaterialTheme.typography.bodySmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                when {
                    running -> TextButton(onClick = { downloadJob?.cancel() }) { Text(stringResource(R.string.bot_services_cancel)) }
                    state.saved != null -> {
                        TextButton(onClick = { openDownload(state) }) { Text(stringResource(R.string.bot_services_download_open)) }
                        TextButton(onClick = { download = null }) { Text(stringResource(R.string.bot_ui_close)) }
                    }
                    else -> TextButton(onClick = { download = null }) { Text(stringResource(R.string.bot_services_download_dismiss)) }
                }
            }
            if (running) {
                val total = state.total
                if (total != null && total > 0) LinearProgressIndicator(progress = { (state.written.toFloat() / total).coerceIn(0f, 1f) }, Modifier.fillMaxWidth())
                else LinearProgressIndicator(Modifier.fillMaxWidth())
            }
        }
    }

    private fun scanPairing(result: (String?) -> Unit) {
        runCatching { BotQrScanner.create().scan(this, result) { result(null) } }.onFailure { result(null) }
    }

    @Suppress("SetJavaScriptEnabled")
    private fun createWebView(service: BotService): WebView {
        check(BotServices.supportsIsolation())
        val requestedBot = intent.getStringExtra(EXTRA_BOT)
        val requestedThread = intent.getStringExtra(EXTRA_THREAD)
        // Same-host instrumentation control only; all normal hosts retain the product subclass.
        val usePlatformFixture = BuildConfig.DEBUG && packageName == "io.woowtech.agent.pocomediaqa" &&
            service.origin == "https://web-entry-fixture.invalid" && debugWebFixture != null &&
            debugUsePlatformWebViewForFixture
        val view = if (usePlatformFixture) WebView(this) else BotInputPreservingWebView(this)
        try {
            // Must be the first call on this WebView. Never fall back to the default cookie profile.
            WebViewCompat.setProfile(view, service.profileName)
            // WebView uses LayoutParams to resolve percentage-height HTML. The default
            // WRAP_CONTENT can collapse the document even when Compose measures a viewport.
            view.layoutParams = android.view.ViewGroup.LayoutParams(
                android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                android.view.ViewGroup.LayoutParams.MATCH_PARENT,
            )
            view.isSaveEnabled = false
            view.isSaveFromParentEnabled = false
            // The page colour from the first frame, not white until the page has loaded.
            view.setBackgroundColor(if (darkAppearance) 0xff121212.toInt() else 0xfffcfcfc.toInt())
            owners[view] = service
            activeService = service
            webView = view
            mainFrameFailures.navigating()
            view.settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = true
                allowFileAccess = false
                allowContentAccess = false
                @Suppress("DEPRECATION")
                allowFileAccessFromFileURLs = false
                @Suppress("DEPRECATION")
                allowUniversalAccessFromFileURLs = false
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                javaScriptCanOpenWindowsAutomatically = false
                setSupportMultipleWindows(false)
                setGeolocationEnabled(true)
                mediaPlaybackRequiresUserGesture = true
                builtInZoomControls = true
                displayZoomControls = false
            }
            WebViewCompat.getProfile(view).cookieManager.setAcceptThirdPartyCookies(view, false)
            BotWebShareBridge.install(this, view, service.id, service.profileName, service.origin,
                isSelected = { shareEligible(view, service) },
                canOpenChooser = { allowShareChooser(view, service) })?.let { shareBridges[view] = it }
            if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) runCatching {
                WebViewCompat.addDocumentStartJavaScript(view, BotWorkspaceDownloads.script(this), setOf(service.origin))
            }
            view.webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                    val url = request.url.toString()
                    val hostAction = BotWorkspaceAppearance.action(url, request.isForMainFrame, request.hasGesture(),
                        webView === view && current(service) && service.policy.allows(view.url.orEmpty()))
                    if (hostAction != null) {
                        if (hostAction == "services") choosing = true
                        else startActivity(BotPushSettingsActivity.intent(this@BotServiceActivity))
                        return true
                    }
                    if (service.policy.allows(url)) return false
                    if (request.isForMainFrame && request.hasGesture() && safeExternal(url)) requestExternal(service, view, url)
                    else if (request.isForMainFrame && webView === view) status = R.string.bot_services_navigation_blocked
                    return true
                }
                override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                    if (BuildConfig.BOT_VIEWPORT_DIAGNOSTICS && service.policy.allows(request.url.toString()) &&
                        request.url.path?.matches(Regex("/api/bots/[^/]+/tasks/[^/]+")) == true) {
                        android.util.Log.i("BotRouteQA", "switchTask method=" + request.method +
                            " expectedTarget=" + (request.url.path == "/api/bots/$requestedBot/tasks/$requestedThread"))
                    }
                    // Web content keeps its ordinary HTTPS dependencies. No native privilege is granted to them.
                    val scheme = request.url.scheme
                    val allowed = if (request.isForMainFrame) service.policy.allows(request.url.toString())
                        else scheme == "https" || service.policy.allows(request.url.toString())
                    if (allowed && BuildConfig.DEBUG && service.origin == "https://web-entry-fixture.invalid" && service.policy.allows(request.url.toString())) {
                        debugWebFixture?.invoke(request.url.toString())?.let { return it }
                    }
                    return if (allowed) null else WebResourceResponse("text/plain", "utf-8", 403, "Blocked", emptyMap(), ByteArrayInputStream(byteArrayOf()))
                }
                // Same-document history/fragment navigation need not call onPageStarted.
                override fun doUpdateVisitedHistory(view: WebView, url: String?, isReload: Boolean) {
                    super.doUpdateVisitedHistory(view, url, isReload)
                    shareBridges[view]?.historyNavigation()
                    if (webView === view && pendingExternal?.view === view) pendingExternal = null
                }
                override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) {
                    shareBridges[view]?.beforeNavigation()
                    fullscreen.invalidate(view)
                    if (webView === view) {
                        if (pendingExternal?.view === view) pendingExternal = null
                        fileMediaWarning?.dismiss(); fileMediaWarning = null
                        mediaPermissions.invalidate(view)
                        locationPermissions.cancelPending()
                        cancelFileSelection(view)
                        pageStarts++; loading = true; integrated = false; finishedAt = 0L
                        mainFrameFailures.started(url, pageStarts)
                        // A sign-in page was shown; the next page is the workspace, whose list opens behind the transition page.
                        if (revealed && landOnList) {
                            transitionFrom = pageStarts - 1; transitionText = R.string.bot_services_opening_list; revealed = false; transition++
                        }
                    }
                    if (BuildConfig.BOT_VIEWPORT_DIAGNOSTICS) {
                        val uri = runCatching { Uri.parse(url) }.getOrNull()
                        android.util.Log.i("BotRouteQA", "pageStart sameOrigin=" + service.policy.allows(url.orEmpty()) +
                            " targetQueryMatches=" + (requestedThread != null && uri?.getQueryParameter("thread") == requestedThread &&
                            uri?.getQueryParameter("bot") == requestedBot))
                    }
                }
                override fun onPageCommitVisible(view: WebView, url: String?) {
                    super.onPageCommitVisible(view, url)
                    shareBridges[view]?.bind(url)
                }
                override fun onPageFinished(view: WebView, url: String?) {
                    if (webView === view) {
                        loading = false; finishedAt = System.currentTimeMillis()
                        // A later document loaded without a failure of its own (a 5xx page that reloaded itself after the server
                        // came back, say): the website works again, so the error page goes.
                        if (mainFrameFailures.finished(url, pageStarts) && loadError != null) clearLoadError()
                    }
                    applyAppearance(view)
                    for (delay in listOf(250L, 1000L, 3000L)) view.postDelayed({
                        if (webView === view && !isDestroyed) applyAppearance(view)
                    }, delay)
                    if (BuildConfig.BOT_VIEWPORT_DIAGNOSTICS) view.postDelayed({
                        if (webView === view && current(service) && service.policy.allows(view.url.orEmpty())) {
                            view.evaluateJavascript(BotViewportDiagnostics.script) { result ->
                                // Fixed geometry-only script: no URL, text, input, cookie or storage reads.
                                result.chunked(2800).forEachIndexed { index, chunk ->
                                    android.util.Log.i("BotViewportQA", "part=" + index + " " + chunk)
                                }
                            }
                        }
                    }, 2000)
                    if (service.policy.allows(url.orEmpty())) runCatching { BotServices.onSessionMayHaveChanged(service) }
                }
                // Only the main frame's failure covers the page; a failed image or script never does.
                override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                    if (!request.isForMainFrame) return
                    if (webView !== view) { noteParkedFailure(view, service); return }
                    loading = false
                    val raw = BotServiceLoadErrors.fromWebError(error.errorCode, error.description?.toString(), online(), service.policy.insecureLan)
                    // A cancelled certificate error may be followed by a vague report of the same load; it stays a certificate error.
                    val kind = BotServiceLoadErrors.merge(loadError?.kind, raw)
                    showLoadError(BotServiceLoadErrors.of(kind, service.origin), request.url.toString())
                }
                override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) {
                    if (!request.isForMainFrame) return
                    // 404/410 (a single-page app's deep link) and Cloudflare's 503 check stay with the website.
                    val kind = BotServiceLoadErrors.fromHttpStatus(response.statusCode, response.responseHeaders) ?: return
                    if (webView !== view) { noteParkedFailure(view, service); return }
                    loading = false
                    showLoadError(BotServiceLoadErrors.of(kind, service.origin, response.statusCode), request.url.toString())
                }
                override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) {
                    // Never proceed: there is no "continue anyway". The service's own address failing TLS means the page
                    // itself cannot load (its sub-resources share the certificate); another site's file is only blocked.
                    handler.cancel()
                    val own = service.policy.allows(error.url.orEmpty())
                    if (webView !== view) { if (own) noteParkedFailure(view, service); return }
                    loading = false
                    if (own) showLoadError(BotServiceLoadErrors.of(BotLoadFailure.CERTIFICATE, service.origin), error.url)
                    else status = R.string.bot_services_tls_error
                }
                override fun onReceivedHttpAuthRequest(view: WebView, handler: HttpAuthHandler, host: String, realm: String) { handler.cancel() }
                override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                    val shown = webView === view
                    destroy(view)
                    if (shown) showLoadError(BotServiceLoadErrors.of(BotLoadFailure.PAGE_CRASHED, service.origin), null)
                    return true
                }
            }
            view.webChromeClient = object : WebChromeClient() {
                override fun onShowCustomView(customView: android.view.View, callback: CustomViewCallback) {
                    val eligible = !isFinishing && !isDestroyed && lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
                        revealed && !choosing && !managing && !pairingSetup && !confirmLogout && !confirmRemove &&
                        foreignDownload == null && pendingExternal == null && fileMediaWarning?.isShowing != true && !filePickerInFlight && webView === view &&
                        view !in destroyed && selectedService == service.id && activeService?.profileName == service.profileName &&
                        current(service) && service.policy.allows(view.url.orEmpty())
                    fullscreen.show(view, customView, callback, eligible)
                }
                override fun onHideCustomView() { fullscreen.hide(view) }
                override fun onPermissionRequest(request: PermissionRequest) {
                    mediaPermissions.request(view, service, pageStarts, request)
                }
                override fun onPermissionRequestCanceled(request: PermissionRequest) {
                    mediaPermissions.cancelled(request)
                }
                override fun onGeolocationPermissionsShowPrompt(origin: String, callback: GeolocationPermissions.Callback) {
                    locationPermissions.request(view, service, pageStarts, origin, callback)
                }
                override fun onGeolocationPermissionsHidePrompt() {
                    if (webView === view) locationPermissions.cancelPending()
                }
                override fun onShowFileChooser(view: WebView, callback: ValueCallback<Array<Uri>>, params: FileChooserParams): Boolean {
                    if (!current(service) || !service.policy.allows(view.url.orEmpty())) return false
                    // A dialog about an earlier chooser request (media warning, shared-files offer) still owns that request.
                    if (filePickerInFlight || webView !== view || selectedService != service.id || fileMediaWarning?.isShowing == true ||
                        locationPermissions.hasPendingPermission() || mediaPermissions.hasPendingPermission()) {
                        callback.onReceiveValue(null)
                        return true
                    }
                    if (mediaPermissions.hasGrantedMedia(view) || locationPermissions.hasGrantedLocation(view)) {
                        // An external picker pauses the Activity. A granted media view must be destroyed
                        // on pause to stop capture, which would silently discard the page and callback.
                        // Keep the page visible and let the user save before choosing to reload it.
                        callback.onReceiveValue(null)
                        if (fileMediaWarning?.isShowing != true) {
                            val generation = pageStarts
                            val warning = AlertDialog.Builder(this@BotServiceActivity)
                                .setTitle(R.string.bot_web_file_after_media_title)
                                .setMessage(when {
                                    mediaPermissions.hasGrantedMedia(view) && locationPermissions.hasGrantedLocation(view) -> R.string.bot_web_file_after_media_and_location_message
                                    mediaPermissions.hasGrantedMedia(view) -> R.string.bot_web_file_after_media_message
                                    else -> R.string.bot_web_file_after_location_message
                                })
                                .setNegativeButton(R.string.bot_web_file_after_media_back, null)
                                .setPositiveButton(R.string.bot_web_file_after_media_reload) { _, _ ->
                                    if (webView === view && pageStarts == generation && current(service)) {
                                        destroy(view)
                                        reload++
                                    }
                                }.create()
                            fileMediaWarning = warning
                            warning.setOnDismissListener { if (fileMediaWarning === warning) fileMediaWarning = null }
                            warning.show()
                        }
                        return true
                    }
                    fileCallback?.onReceiveValue(null)
                    fileCallback = callback
                    fileOwner = service.profileName
                    fileView = view
                    fileGeneration = pageStarts
                    val types = params.acceptTypes.filter { it.matches(Regex("[A-Za-z0-9.+*-]+/[A-Za-z0-9.+*-]+")) }.take(16)
                    val picker = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                        .setType(types.singleOrNull() ?: "*/*")
                        .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, params.mode == FileChooserParams.MODE_OPEN_MULTIPLE)
                    if (types.isNotEmpty()) picker.putExtra(Intent.EXTRA_MIME_TYPES, types.toTypedArray())
                    // Owner 2026-12-25: files just shared to this service from another app come first, once (BotShareInActivity).
                    val offer = BotShareInbox.peekWeb(service.id, service.profileName, System.currentTimeMillis())
                    val offered = offer?.let {
                        BotShareInPolicy.forChooser(it.files, BotShareInFile::name, BotShareInFile::mime, params.acceptTypes,
                            params.mode == FileChooserParams.MODE_OPEN_MULTIPLE)
                    }.orEmpty()
                    if (offer != null && offered.isNotEmpty()) offerSharedFiles(view, service, offer, offered, picker)
                    else launchFilePicker(view, picker)
                    return true
                }
            }
            view.setDownloadListener { url, _, disposition, mime, _ ->
                if (webView !== view || !current(service)) return@setDownloadListener
                onDownload(view, service, url, disposition, mime)
            }
            val url = runCatching { BotWebTarget.url(service, intent.getStringExtra(EXTRA_BOT), intent.getStringExtra(EXTRA_THREAD)) }
                .getOrElse { status = R.string.bot_services_navigation_blocked; BotWebTarget.url(service) }
            val explicitTarget = intent.hasExtra(EXTRA_BOT) || intent.hasExtra(EXTRA_THREAD)
            transitionFrom = pageStarts
            val pairing = initialPairing.also { initialPairing = null }
            val validPairingUrl = pairing?.takeIf { it.first == service.id }
                ?.let { runCatching { BotPairingQr.validate(it.second, service.policy) }.getOrNull() }
            if (pairing != null) {
                BotWebSessions.clear(service.profileName)
                pairedViews.add(view)
                if (validPairingUrl == null) status = R.string.bot_services_qr_invalid
            }
            val restored = pairing == null && !explicitTarget && !landOnList && BotWebSessions.restore(service, view)
            if (BuildConfig.BOT_VIEWPORT_DIAGNOSTICS) android.util.Log.i("BotRouteQA",
                "initial explicitTarget=$explicitTarget restored=$restored threadPresent=" + (requestedThread != null))
            if (!restored) {
                // Isolated initialization-order experiment. Release and real sites retain
                // their original navigation; the test hook never receives a pairing URL.
                val schedule = debugInitialNavigationForFixture.takeIf {
                    BuildConfig.DEBUG && packageName == "io.woowtech.agent.pocomediaqa" &&
                        service.origin == "https://web-entry-fixture.invalid" && debugWebFixture != null && pairing == null
                }
                if (schedule == null) view.loadUrl(validPairingUrl ?: url)
                else schedule(view) {
                    if (webView === view && view !in destroyed && !isFinishing && !isDestroyed &&
                        selectedService == service.id && activeService?.profileName == service.profileName && current(service)) {
                        view.loadUrl(url)
                    }
                }
            }
            // Consume only after choosing the initial page so later recreation restores the current route.
            intent.removeExtra(EXTRA_BOT); intent.removeExtra(EXTRA_THREAD)
            return view
        } catch (error: Exception) { destroy(view); throw error }
    }

    private fun logout(registry: BotServiceRegistry, service: BotService, remove: Boolean) {
        if (!BotServices.supportsIsolation()) { status = R.string.bot_services_unsupported; return }
        runCatching {
            val profile = ProfileStore.getInstance().getOrCreateProfile(service.profileName)
            val cookie = profile.cookieManager.getCookie(service.origin + "/api/auth/logout")
            runCatching { BotServices.beforeSessionCleared(service) }
            status = R.string.bot_services_logging_out
            if (remove) registry.remove(service.id) else registry.logout(service.id)
            BotWebSessions.clear(service.profileName)
            destroyWebView()
            downloadJob?.cancel(); download = null; foreignDownload = null
            runCatching { profile.cookieManager.removeAllCookies { profile.cookieManager.flush() } }
            runCatching { profile.webStorage.deleteAllData() }
            cleanupScope.launch {
                // Retire locally immediately, then DELETE with the captured old cookie before logout.
                // A failed DELETE keeps its ledger; logout still attempts server-side session revocation.
                val pushCleared = runCatching { BotServices.beforeRemoteLogout(service) }.getOrDefault(false)
                val revoked = BotWebTransfers.revoke(service, cookie)
                withContext(Dispatchers.Main.immediate) {
                    if (!isDestroyed) status = if (revoked && pushCleared) R.string.bot_services_logged_out else R.string.bot_services_logout_offline
                }
            }
        }.onFailure { status = R.string.bot_services_action_error }
    }
    private fun validExternal(pending: PendingExternal): Boolean =
        !isFinishing && !isDestroyed && lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
            webView === pending.view && pending.view !in destroyed && selectedService == pending.service.id &&
            activeService?.profileName == pending.service.profileName && pageStarts == pending.generation &&
            current(pending.service) && pending.service.policy.allows(pending.view.url.orEmpty()) && safeExternal(pending.url)

    private fun requestExternal(service: BotService, view: WebView, url: String) {
        val candidate = PendingExternal(service, view, pageStarts, url)
        if (validExternal(candidate)) pendingExternal = candidate
    }

    private fun confirmExternal(pending: PendingExternal) {
        if (pendingExternal !== pending) return
        pendingExternal = null
        if (!validExternal(pending)) return
        runCatching { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(pending.url)).addCategory(Intent.CATEGORY_BROWSABLE)) }
            .onFailure { status = R.string.bot_services_load_failed }
    }

    private fun current(service: BotService): Boolean = runCatching {
        val latest = BotServices.registry(this).find(service.id)
        latest?.enabled == true && latest.profileName == service.profileName
    }.getOrDefault(false)

    /** Rechecked at native confirmation and immediately before launching Android's chooser. */
    private fun shareEligible(view: WebView, service: BotService): Boolean =
        !isFinishing && !isDestroyed && lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
            webView === view && view !in destroyed && view.isAttachedToWindow && view.isShown && revealed &&
            selectedService == service.id && activeService?.profileName == service.profileName && current(service) &&
            service.policy.allows(view.url.orEmpty()) && !choosing && !managing && !pairingSetup &&
            !confirmLogout && !confirmRemove && pendingExternal == null && foreignDownload == null &&
            !filePickerInFlight && fileMediaWarning?.isShowing != true
    /** Preserve the current document instead of silently destroying it when a chooser pauses us. */
    private fun allowShareChooser(view: WebView, service: BotService): Boolean {
        if (!shareEligible(view, service)) return false
        if (mediaPermissions.hasPendingPermission() || locationPermissions.hasPendingPermission()) return false
        if (!(mediaPermissions.hasGrantedMedia(view) || locationPermissions.hasGrantedLocation(view))) return true
        if (fileMediaWarning?.isShowing != true) {
            val generation = pageStarts
            val target = view.url
            val warning = AlertDialog.Builder(this)
                .setTitle(R.string.bot_web_share_after_permission_title)
                .setMessage(R.string.bot_web_share_after_permission_message)
                .setNegativeButton(R.string.bot_web_file_after_media_back, null)
                .setPositiveButton(R.string.bot_web_file_after_media_reload) { _, _ ->
                    if (webView === view && view !in destroyed && selectedService == service.id &&
                        activeService?.profileName == service.profileName && pageStarts == generation &&
                        view.url == target && current(service)) {
                        destroy(view)
                        reload++
                    }
                }.create()
            fileMediaWarning = warning
            warning.setOnDismissListener { if (fileMediaWarning === warning) fileMediaWarning = null }
            warning.show()
        }
        return false
    }
    private fun refreshShareAdmission(view: WebView) {
        val bridge = shareBridges[view] ?: return
        val allowed = activeService?.let { shareEligible(view, it) } == true
        if (shareAdmission[view] == allowed) return
        shareAdmission[view] = allowed
        if (allowed) bridge.resume() else bridge.pause()
    }
    private fun pauseShare(view: WebView) {
        shareAdmission[view] = false
        shareBridges[view]?.pause()
    }
    private fun destroyWebView() { webView?.let(::destroy) }
    /** False when Android has no network that can reach the internet; null when it cannot tell. */
    private fun online(): Boolean? = runCatching {
        val manager = getSystemService(android.net.ConnectivityManager::class.java) ?: return null
        val network = manager.activeNetwork ?: return false
        manager.getNetworkCapabilities(network)?.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET) ?: false
    }.getOrNull()
    /**
     * The error page's "use the local assistant": the same as the services sheet's local assistant (close this screen; the
     * local assistant is under it). A notification may have opened this screen on its own; then the local assistant opens
     * first. An explicit intent, so BotResumeEntry does not bring this service back.
     */
    private fun useLocalAssistant() {
        if (isTaskRoot) runCatching { startActivity(Intent(this, com.wangzan101.mika.ui.MainActivity::class.java)) }
        finish()
    }
    private fun retry() {
        clearLoadError()
        startTransition(list = false, R.string.bot_services_reloading)
        webView?.let(::reloadPage) ?: run { reload++ }
    }
    /** Loads the page again; a page that came from a pairing link goes to the service's address instead (the code is used once). */
    private fun reloadPage(view: WebView) {
        shareBridges[view]?.beforeNavigation()
        // A failure of this load may come before its own start: it must not be taken for the earlier page of the same address.
        // (Switching the shown WebView calls navigating() as well, so the parked page's landOnList loadUrl is covered too.)
        if (webView === view) mainFrameFailures.navigating()
        if (view in pairedViews || BotWebSessions.hasPairingHistory(view)) { pairedViews.add(view); view.loadUrl(activeService?.let { BotWebTarget.url(it) } ?: return); view.clearHistory() }
        else view.reload()
    }
    /** Covers the shown page with the error page; [failedUrl] is the failed main-frame address (never shown). */
    private fun showLoadError(error: BotServiceLoadError, failedUrl: String?) {
        loadError = error
        mainFrameFailures.failed(failedUrl, pageStarts)
        if (BuildConfig.BOT_VIEWPORT_DIAGNOSTICS) android.util.Log.i("BotRouteQA", "loadError kind=" + error.kind + " status=" + error.httpStatus)
    }
    private fun clearLoadError() {
        loadError = null
        mainFrameFailures.reset()
    }
    /** A parked page's main frame failed: it is loaded again when its service is shown (it stays out of sight until then). */
    private fun noteParkedFailure(view: WebView, service: BotService) {
        if (parked[service.profileName] === view) parkedFailures += service.profileName
    }
    private fun launchFilePicker(view: WebView, picker: Intent) {
        filePickerInFlight = true
        runCatching { filePicker.launch(picker) }.onFailure {
            filePickerInFlight = false
            cancelFileSelection(view)
        }
    }

    /**
     * The page asked for files while a share from another app waits for this service: offer those first. Using them ends the
     * offer; "choose from phone" or cancel keeps it until it expires. The page, its service and profile are checked again at
     * the answer, as for the system picker's result. The dialog takes the [fileMediaWarning] slot, so a navigation dismisses
     * it and native prompts wait for it.
     */
    private fun offerSharedFiles(view: WebView, service: BotService, offer: BotShareInWebOffer, files: List<BotShareInFile>, picker: Intent) {
        val generation = pageStarts
        var answered = false
        fun stillCurrent() = !isFinishing && !isDestroyed && webView === view && view !in destroyed && fileView === view &&
            fileGeneration == generation && pageStarts == generation && selectedService == service.id &&
            activeService?.profileName == service.profileName && current(service) && service.policy.allows(view.url.orEmpty())
        val dialog = AlertDialog.Builder(this)
            .setTitle(R.string.bot_share_in_offer_title)
            .setMessage(getString(R.string.bot_share_in_offer_message, (BotShareInPolicy.WEB_OFFER_MS / 60_000L).toInt()))
            .setPositiveButton(resources.getQuantityString(R.plurals.bot_share_in_offer_use, files.size, files.size)) { _, _ ->
                answered = true
                val valid = stillCurrent() && System.currentTimeMillis() < offer.expiresAt
                // End it first: one use, even if the page goes away right after.
                if (!BotShareInbox.endWeb(offer) || !valid) { cancelFileSelection(view); return@setPositiveButton }
                val callback = fileCallback
                fileCallback = null; fileOwner = null; fileView = null; fileGeneration = -1
                callback?.onReceiveValue(files.map { Uri.parse(it.uri) }.toTypedArray())
            }
            .setNeutralButton(R.string.bot_share_in_offer_pick) { _, _ ->
                answered = true
                if (stillCurrent()) launchFilePicker(view, picker) else cancelFileSelection(view)
            }
            .setNegativeButton(R.string.bot_services_cancel, null)
            .create()
        fileMediaWarning = dialog
        dialog.setOnDismissListener {
            if (fileMediaWarning === dialog) fileMediaWarning = null
            if (!answered) cancelFileSelection(view)
        }
        dialog.show()
    }

    private fun cancelFileSelection(view: WebView) {
        if (fileView !== view) return
        val callback = fileCallback
        fileCallback = null; fileOwner = null; fileView = null; fileGeneration = -1
        callback?.onReceiveValue(null)
    }
    private fun destroy(view: WebView) {
        if (!destroyed.add(view)) return
        shareAdmission.remove(view)
        shareBridges.remove(view)?.close()
        if (pendingExternal?.view === view) pendingExternal = null
        fullscreen.invalidate(view)
        if (webView === view) { fileMediaWarning?.dismiss(); fileMediaWarning = null }
        if (webView === view) locationPermissions.cancelPending()
        locationPermissions.destroyed(view)
        mediaPermissions.destroyed(view)
        cancelFileSelection(view)
        parked.entries.removeAll { it.value === view }
        owners.remove(view)?.let { service ->
            if (current(service) && view !in pairedViews) runCatching { BotWebSessions.save(service, view) }
            else BotWebSessions.clear(service.profileName)
        }
        if (webView === view) {
            fileCallback?.onReceiveValue(null); fileCallback = null
            webView = null; activeService = null
        }
        (view.parent as? android.view.ViewGroup)?.removeView(view)
        view.stopLoading()
        view.webChromeClient = null
        view.destroy()
    }
    override fun onPause() {
        pendingExternal = null
        // Out of sight without being closed (Home, another app, a sheet on top): opening the app again comes back here. On
        // pause, not stop: the emulator test opened the app 0.17 s after Home, before onStop.
        if (!isFinishing && !isChangingConfigurations) selectedService?.let { BotResumeEntry.left(this, it) }
        sessionHints?.cancel()
        fileMediaWarning?.dismiss(); fileMediaWarning = null
        webView?.let { view ->
            pauseShare(view)
            fullscreen.invalidate(view)
            mediaPermissions.activityPaused(view)
            locationPermissions.activityPaused()
            if (mediaPermissions.hasGrantedMedia(view) || locationPermissions.hasGrantedLocation(view)) {
                // A parked/background WebView may otherwise keep a media stream alive.
                destroy(view)
                reload++
            } else view.onPause()
        }
        super.onPause()
    }
    override fun onStop() {
        // A system permission prompt may pause us, but leaving the task cancels its request.
        webView?.let { mediaPermissions.invalidate(it) }
        locationPermissions.cancelPending()
        super.onStop()
    }
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) webView?.post { mediaPermissions.hostActive() }
    }
    override fun onResume() {
        super.onResume(); webView?.onResume(); webView?.let(::applyAppearance)
        // AndroidX dispatches RESUMED after this callback; bind only after that event.
        webView?.let { view -> view.post { refreshShareAdmission(view) } }
        webView?.post { mediaPermissions.hostActive() }
        // Pairing can complete inside the SPA without navigation. Parent may re-check /api/auth/session.
        sessionHints?.cancel()
        sessionHints = scope.launch {
            while (isActive) {
                activeService?.let { if (current(it)) runCatching { BotServices.onSessionMayHaveChanged(it) } }
                delay(15_000)
            }
        }
    }
    /** Closed by the user (Back, the local assistant, leaving a removed service): opening the app again shows the history. */
    override fun finish() { BotResumeEntry.returned(this); super.finish() }
    override fun onDestroy() {
        if (BuildConfig.BOT_VIEWPORT_DIAGNOSTICS) android.util.Log.i("BotRouteQA", "activityDestroy configChange=$isChangingConfigurations")
        fullscreen.close()
        parked.values.toList().forEach(::destroy); destroyWebView(); scope.cancel(); super.onDestroy()
    }

    companion object {
        // Instrumentation may serve an in-memory page only for this reserved invalid test origin in debug builds.
        @Volatile internal var debugWebFixture: ((String) -> WebResourceResponse?)? = null
        @Volatile internal var debugUsePlatformWebViewForFixture: Boolean = false
        @Volatile internal var debugInitialNavigationForFixture: ((WebView, () -> Unit) -> Unit)? = null
        private val cleanupScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        const val EXTRA_MANAGE = "woowbot.manage"
        private const val EXTRA_PAIR_TICKET = "woowbot.pairTicket"
        private const val EXTRA_SERVICE = "woowbot.serviceId"
        private const val EXTRA_BOT = "woowbot.botId"
        private const val EXTRA_THREAD = "woowbot.threadId"
        private const val EXTRA_RESUME = "woowbot.resume"
        fun openPairing(context: Context, serviceId: String, url: String) {
            val ticket = BotWebPairingHandoff.put(serviceId, url)
            try { context.startActivity(intent(context, serviceId).putExtra(EXTRA_PAIR_TICKET, ticket)) }
            catch (error: Exception) { BotWebPairingHandoff.discard(ticket); throw error }
        }
        fun resumeIntent(context: Context, serviceId: String): Intent = intent(context, serviceId).putExtra(EXTRA_RESUME, true)
        fun intent(context: Context, serviceId: String, botId: String? = null, threadId: String? = null): Intent =
            Intent(context, BotServiceActivity::class.java).putExtra(EXTRA_SERVICE, serviceId)
                .apply {
                    if (botId != null) putExtra(EXTRA_BOT, botId)
                    if (threadId != null) putExtra(EXTRA_THREAD, threadId)
                }

        private fun safeExternal(url: String): Boolean = runCatching {
            val uri = java.net.URI(url)
            url.length <= BotOrigin.MAX_URL && uri.scheme == "https" && uri.host != null && uri.rawUserInfo == null
        }.getOrDefault(false)
    }
}

/**
 * Outside any layout scope, so the plain AnimatedVisibility is the one used. It covers at once (a fade-in would show the new
 * page's first frame, and HyperOS then turns the status bar white for a moment) and fades out onto the bot list.
 */
@Composable
private fun ServiceTransitionOverlay(visible: Boolean, name: String, text: String) {
    AnimatedVisibility(visible, enter = EnterTransition.None, exit = fadeOut(tween(220))) { ServiceTransition(name, text, blocking = visible) }
}

/**
 * Shown while a service opens, instead of the website's own connecting screen and a bare bar with the address: the page
 * colour, the robot tile, the service name and a quiet spinner. While it is up it takes the taps meant for the page under
 * it; while it fades out they reach the page, so a bot tapped right after the list shows opens.
 */
@Composable
private fun ServiceTransition(name: String, text: String, blocking: Boolean) {
    val c = MikaTheme.colors
    Column(Modifier.fillMaxSize().background(c.bg).then(if (blocking) Modifier.pointerInput(Unit) { detectTapGestures { } } else Modifier),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        BotUiAvatar(BotUiProfile(color = 1, palette = 2), Modifier.size(56.dp))
        Spacer(Modifier.height(16.dp))
        Text(name, Modifier.padding(horizontal = 32.dp), color = c.ink, fontSize = 17.sp, lineHeight = 24.sp, fontWeight = FontWeight.SemiBold,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
        Spacer(Modifier.height(6.dp))
        Text(text, Modifier.padding(horizontal = 32.dp), color = c.ink2, fontSize = 14.sp, lineHeight = 20.sp)
        Spacer(Modifier.height(20.dp))
        CircularProgressIndicator(Modifier.size(20.dp), color = c.ink3, strokeWidth = 2.dp, trackColor = Color.Transparent)
    }
}

/**
 * Owner 2026-12-25: a service that cannot open gets a page in woowtechbot's style instead of a one-line message: the page
 * colour, a neutral icon tile (red only for a blocked certificate), a title, the host, a plain reason and three ways on:
 * retry, the local assistant, the services list. Same tokens and pill buttons as the rest of the woowtechbot screens. It
 * takes the taps meant for the failed page under it and scrolls when the text is large.
 */
@Composable
private fun ServiceErrorPage(error: BotServiceLoadError, onRetry: () -> Unit, onUseLocal: () -> Unit, onServices: () -> Unit) {
    val c = MikaTheme.colors
    val certificate = error.kind == BotLoadFailure.CERTIFICATE
    Box(Modifier.fillMaxSize().background(c.bg).pointerInput(Unit) { detectTapGestures { } }, contentAlignment = Alignment.Center) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 32.dp, vertical = 24.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            Box(Modifier.size(56.dp).clip(RoundedCornerShape(16.dp)).background(if (certificate) c.badSoft else c.neutralSoft),
                contentAlignment = Alignment.Center) {
                Icon(serviceErrorIcon(error.kind), null, Modifier.size(28.dp), tint = if (certificate) c.bad else c.ink2)
            }
            Spacer(Modifier.height(16.dp))
            Text(stringResource(R.string.bot_service_error_title),
                Modifier.semantics { heading(); liveRegion = LiveRegionMode.Polite },
                color = c.ink, fontSize = 17.sp, lineHeight = 24.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
            if (error.host.isNotBlank()) {
                Spacer(Modifier.height(4.dp))
                Text(stringResource(R.string.bot_service_error_host_label, error.host), color = c.ink3, fontSize = 13.sp, lineHeight = 18.sp,
                    textAlign = TextAlign.Center, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            Spacer(Modifier.height(8.dp))
            Text(serviceErrorReason(error), color = c.ink2, fontSize = 14.sp, lineHeight = 20.sp, textAlign = TextAlign.Center)
            Spacer(Modifier.height(24.dp))
            Column(Modifier.widthIn(max = 320.dp).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                // 48 dp: the minimum touch target, also with the largest font.
                BotUiPillButton(stringResource(R.string.bot_services_retry), onRetry, Modifier.heightIn(min = 48.dp),
                    icon = MikaIcons.Refresh, primary = true)
                BotUiPillButton(stringResource(R.string.bot_service_error_use_local, stringResource(R.string.app_name)), onUseLocal,
                    Modifier.heightIn(min = 48.dp), icon = MikaIcons.Home)
                Box(Modifier.fillMaxWidth().heightIn(min = 48.dp).clip(CircleShape).clickable(role = Role.Button, onClick = onServices),
                    contentAlignment = Alignment.Center) {
                    Text(stringResource(R.string.bot_service_error_services), color = c.ink2, fontSize = 14.sp, lineHeight = 18.sp,
                        fontWeight = FontWeight.Medium, textAlign = TextAlign.Center)
                }
            }
        }
    }
}

private fun serviceErrorIcon(kind: BotLoadFailure): ImageVector = when (kind) {
    BotLoadFailure.OFFLINE -> MikaIcons.Globe
    BotLoadFailure.HOST_NOT_FOUND -> MikaIcons.Search
    BotLoadFailure.LAN_UNREACHABLE -> MikaIcons.Home
    BotLoadFailure.TIMEOUT -> MikaIcons.Clock
    BotLoadFailure.CERTIFICATE -> MikaIcons.Lock
    BotLoadFailure.PAGE_CRASHED -> MikaIcons.Refresh
    BotLoadFailure.UNREACHABLE, BotLoadFailure.SERVER, BotLoadFailure.BUSY, BotLoadFailure.UNKNOWN -> MikaIcons.Warning
}

@Composable
private fun serviceErrorReason(error: BotServiceLoadError): String {
    val status = error.httpStatus
    return when (error.kind) {
        BotLoadFailure.OFFLINE -> stringResource(R.string.bot_service_error_offline)
        BotLoadFailure.HOST_NOT_FOUND -> stringResource(R.string.bot_service_error_host_not_found)
        BotLoadFailure.LAN_UNREACHABLE -> stringResource(R.string.bot_service_error_lan_unreachable)
        BotLoadFailure.UNREACHABLE -> stringResource(R.string.bot_service_error_unreachable)
        BotLoadFailure.TIMEOUT -> stringResource(R.string.bot_service_error_timeout)
        BotLoadFailure.CERTIFICATE -> stringResource(R.string.bot_service_error_certificate)
        BotLoadFailure.SERVER -> if (status != null) stringResource(R.string.bot_service_error_server, status)
            else stringResource(R.string.bot_service_error_unreachable)
        BotLoadFailure.BUSY -> stringResource(R.string.bot_service_error_busy)
        BotLoadFailure.PAGE_CRASHED -> stringResource(R.string.bot_service_error_crashed)
        BotLoadFailure.UNKNOWN -> stringResource(R.string.bot_service_error_unknown)
    }
}
