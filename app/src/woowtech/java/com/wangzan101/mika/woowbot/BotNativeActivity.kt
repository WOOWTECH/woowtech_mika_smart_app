package com.wangzan101.mika.woowbot

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.activity.compose.setContent
import androidx.compose.foundation.clickable
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.viewinterop.AndroidView
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import com.wangzan101.mika.i18n.AppLanguage
import com.wangzan101.mika.ui.BotUiPillButton
import com.wangzan101.mika.ui.BotUiTextField
import com.wangzan101.mika.ui.BotUiBubblePalette
import com.wangzan101.mika.ui.BotUiType
import com.wangzan101.mika.ui.CornerGradient
import com.wangzan101.mika.ui.MarkdownText
import com.wangzan101.mika.ui.hugAtMost
import com.wangzan101.mika.ui.theme.MikaIcons
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.theme.appearanceDark
import com.wangzan101.mika.woowbot.push.BotPushBootstrap
import com.wangzan101.mika.woowbot.push.BotPushRuntime
import com.wangzan101.mika.woowbot.push.BotPushServiceIdentity
import com.wangzan101.mika.woowbot.push.BotPushTapEntry
import com.wangzan101.mika.core.woowbot.push.BotNativePushNavigation
import com.wangzan101.mika.core.woowbot.push.BotNativeTapStatus
import com.wangzan101.mika.core.woowbot.push.BotNativeTapDecision
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.*

/** An independent native session; it never loads the pairing page or installs a WebView cookie. */
private class BotPairingValidationFailure(cause: Throwable) : Exception(cause)

class BotNativeActivity : ComponentActivity() {
    override fun attachBaseContext(newBase: Context) = super.attachBaseContext(AppLanguage.wrap(newBase))
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!BuildConfig.WOOWTECHBOT_ENABLED) { finish(); return }
        // Stale native targets survive upgrades: Play exposes only explicit, target-free recovery.
        if (BuildConfig.PLAY_EDITION && !recoveryEntryAllowed(intent)) { finish(); return }
        val tapIdentity = intent.getStringExtra(EXTRA_TAP_IDENTITY)
        val deliveryKey = intent.getStringExtra(EXTRA_DELIVERY_KEY)
        if (invalidTapIntent(intent)) {
            finish(); return
        }
        if (tapIdentity != null) {
            when (BotPushServiceIdentity.nativeTapStatus(this, intent.getStringExtra(EXTRA_CONNECTION_ID).orEmpty(), tapIdentity)) {
                BotNativeTapStatus.REJECT -> { BotPushTapEntry.finishNative(this, deliveryKey!!, tapIdentity, false); finish(); return }
                BotNativeTapStatus.RETRY -> { finish(); return }
                BotNativeTapStatus.VERIFIED -> Unit
            }
        }
        // Pairing secrets must not end up in Android's task snapshots.
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        setContent { MikaTheme(dark = appearanceDark()) { Screen() } }
    }
    override fun onDestroy() {
        val key = intent.getStringExtra(EXTRA_DELIVERY_KEY)
        val identity = intent.getStringExtra(EXTRA_TAP_IDENTITY)
        if (key != null && identity != null) BotPushTapEntry.releaseNative(key, identity)
        super.onDestroy()
    }

    @Composable private fun Screen() {
        val scope = rememberCoroutineScope()
        val focusManager = LocalFocusManager.current
        val store = remember { BotNativeStore(this) }
        val recoveryOnly = BuildConfig.PLAY_EDITION && intent.getBooleanExtra(BotServicesActivity.EXTRA_NATIVE_RECOVERY_ONLY, false)
        var initial by remember { mutableStateOf(runCatching { store.allForPairingEntry() }) }
        var selected by remember { mutableStateOf(if (recoveryOnly) null else initial.getOrDefault(emptyList()).firstOrNull { it.id == intent.getStringExtra(EXTRA_CONNECTION_ID) }) }
        var invite by remember { mutableStateOf<BotPairingInvite?>(null) }
        var connected by remember { mutableStateOf<BotNativeConnection?>(null) }
        var link by remember { mutableStateOf("") }
        var address by remember { mutableStateOf("") }
        var code by remember { mutableStateOf("") }
        val initialFailure = initial.exceptionOrNull()
        var storageNotice by remember { mutableStateOf<Int?>(initialFailure?.takeIf(::nativeStoreNeedsRefresh)
            ?.let { nativeStoreErrorText(it, R.string.bot_services_storage_error) }) }
        var error by remember { mutableStateOf<Int?>(initialFailure?.takeUnless(::nativeStoreNeedsRefresh)
            ?.let { R.string.bot_services_storage_error }) }
        var busy by remember { mutableStateOf(false) }
        var recoveryReview by remember { mutableStateOf<BotNativeDuplicateStage?>(null) }
        var recoveryFeedback by remember { mutableStateOf<Int?>(null) }
        var recoverySupportCode by remember { mutableStateOf<String?>(null) }
        val recoveryAuthenticator = remember { BotNativeRecoveryAuthenticator(this) }
        DisposableEffect(recoveryAuthenticator) { onDispose { recoveryAuthenticator.cancel() } }
        var scanning by remember { mutableStateOf(false) }
        var torch by remember { mutableStateOf(false) }
        val cameraPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            scanning = granted
            if (!granted) error = R.string.bot_pair_camera_permission
        }
        val c = MikaTheme.colors
        SideEffect {
            if (selected == null) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
        if (selected != null) {
            NativeChat(selected!!, onBack = {
                window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                selected = null
            }, onLogout = { entry ->
                scope.launch {
                    val result = runCatching { BotPushBootstrap.retireNative(this@BotNativeActivity, entry.id) }
                    selected = null
                    result.exceptionOrNull()?.let { failure ->
                        if (nativeStoreNeedsRefresh(failure)) {
                            storageNotice = nativeStoreErrorText(failure, R.string.bot_services_storage_error)
                            BotPushBootstrap.nativeChanged(this@BotNativeActivity)
                        }
                    }
                    if (result.getOrDefault(false) != true)
                        error = result.exceptionOrNull()?.let { nativeStoreErrorText(it, R.string.bot_services_storage_error) }
                            ?: R.string.bot_services_storage_error
                }
            })
        } else if (connected != null) {
            Column(Modifier.fillMaxSize().background(c.bg).safeDrawingPadding().padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(20.dp)) {
                PairingHeader { finish() }
                Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)).background(c.surface).padding(30.dp),
                    horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    Box(Modifier.size(58.dp).clip(CircleShape).background(Color(0xFF1C4535)), contentAlignment = Alignment.Center) {
                        Icon(MikaIcons.Check, null, Modifier.size(32.dp), tint = Color(0xFF35D390))
                    }
                    Text(stringResource(R.string.bot_pair_success), color = c.ink, fontSize = 23.sp)
                    Text(stringResource(R.string.bot_pair_connected), color = c.ink2)
                }
                BotUiPillButton(stringResource(R.string.bot_pair_open), primary = true, onClick = {
                    selected = connected
                    connected = null
                })
            }
        } else {
            Column(Modifier.fillMaxSize().background(c.bg).safeDrawingPadding().verticalScroll(rememberScrollState()).padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp)) {
                PairingHeader(title = if (recoveryOnly) R.string.bot_native_recovery_title else R.string.bot_pair_title) { finish() }
                if (recoveryOnly && initial.isSuccess) Text(stringResource(R.string.bot_native_recovery_no_action), color = c.ink2)
                if (!recoveryOnly) {
                Box(Modifier.fillMaxWidth().height(240.dp).clip(RoundedCornerShape(24.dp)).background(c.surface)) {
                    if (scanning && invite == null) {
                        val scanner = remember {
                            runCatching { BotInlineScanner.create(this@BotNativeActivity, { raw ->
                                scanning = false
                                invite = runCatching { BotPairingInvite.qr(raw) }.getOrNull()
                                error = if (invite == null) R.string.bot_native_invalid else null
                            }, { scanning = false; error = R.string.bot_services_qr_failed }) }.getOrNull()
                        }
                        if (scanner != null) {
                            DisposableEffect(scanner) { onDispose { scanner.close() } }
                            AndroidView(factory = { scanner.view }, modifier = Modifier.fillMaxSize())
                            Box(Modifier.align(Alignment.Center).size(150.dp).border(2.dp, Color.White.copy(alpha = .7f), RoundedCornerShape(20.dp)))
                            val torchLabel = stringResource(if (torch) R.string.bot_pair_torch_off else R.string.bot_pair_torch_on)
                            Text("⚡", Modifier.align(Alignment.BottomEnd).padding(16.dp).semantics { contentDescription = torchLabel }.clip(CircleShape)
                                .background(c.surface).clickable { torch = !torch; scanner.setTorch(torch) }.padding(14.dp), color = c.ink)
                        } else Text(stringResource(R.string.bot_services_qr_failed), Modifier.align(Alignment.Center), color = c.bad)
                    } else {
                        Column(Modifier.align(Alignment.Center).padding(20.dp), horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(12.dp)) {
                            Icon(MikaIcons.Camera, null, Modifier.size(40.dp), tint = c.ink2)
                            BotUiPillButton(stringResource(R.string.bot_services_scan_qr), enabled = initial.isSuccess && storageNotice == null && !busy, onClick = {
                                if (ContextCompat.checkSelfPermission(this@BotNativeActivity, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED)
                                    scanning = true
                                else cameraPermission.launch(Manifest.permission.CAMERA)
                            })
                        }
                    }
                }
                Text(stringResource(R.string.bot_pair_scan_hint), color = c.ink2, fontSize = 14.sp)
                Text(stringResource(R.string.bot_pair_link_label), color = c.ink2)
                PairingField(stringResource(R.string.bot_pair_link_placeholder), link) { link = it.take(BotOrigin.MAX_URL) }
                BotUiPillButton(stringResource(R.string.bot_pair_link_continue), enabled = initial.isSuccess && storageNotice == null && link.isNotBlank() && !busy, onClick = {
                    val parsed = runCatching { BotPairingInvite.qr(link.trim()) }.getOrNull()
                    if (parsed != null) focusManager.clearFocus()
                    invite = parsed
                    error = if (invite == null) R.string.bot_native_invalid else null
                })
                Text(stringResource(R.string.bot_native_manual), color = c.ink2)
                PairingField(stringResource(R.string.bot_services_address), address) { address = it.take(BotOrigin.MAX_URL) }
                PairingField(stringResource(R.string.bot_native_code), code) { code = it.take(256) }
                Text(stringResource(R.string.bot_pair_code_hint), color = c.ink2, fontSize = 14.sp)
                BotUiPillButton(stringResource(R.string.bot_native_continue), enabled = initial.isSuccess && storageNotice == null && !busy, onClick = {
                    val parsed = runCatching { BotPairingInvite.manual(address, code) }.getOrNull()
                    if (parsed != null) focusManager.clearFocus()
                    invite = parsed
                    error = if (invite == null) R.string.bot_native_invalid else null
                })
                }
                (storageNotice ?: error)?.let { Text(stringResource(it), color = c.bad) }
                recoveryFeedback?.let { Text(stringResource(it), color = c.ink2) }
                recoverySupportCode?.let { code ->
                    SelectionContainer { Text(stringResource(R.string.bot_native_recovery_support_code) + " " + code, color = c.ink2) }
                }
                if (storageNotice == R.string.bot_native_store_recovery) {
                    BotUiPillButton(stringResource(R.string.bot_native_recovery_review), enabled = !busy, onClick = {
                        busy = true
                        recoveryFeedback = null
                        recoverySupportCode = null
                        scope.launch {
                            val (candidate, supportCode) = withContext(Dispatchers.IO) {
                                val reviewed = runCatching { store.inspectDuplicateStage() }.getOrNull()
                                reviewed to if (reviewed == null) runCatching { store.recoverySupportCode() }.getOrNull() else null
                            }
                            busy = false
                            if (candidate == null) {
                                recoveryFeedback = R.string.bot_native_recovery_support
                                recoverySupportCode = supportCode
                            }
                            else recoveryReview = candidate
                        }
                    })
                }
                if (storageNotice == R.string.bot_native_store_unknown) {
                    BotUiPillButton(stringResource(R.string.bot_native_unknown_refresh), enabled = !busy, onClick = {
                        busy = true
                        recoveryFeedback = null
                        recoverySupportCode = null
                        invite = null
                        code = ""
                        link = ""
                        scope.launch {
                            val result = withContext(Dispatchers.IO) { runCatching { store.refreshAfterUnknown() } }
                            busy = false
                            result.onSuccess {
                                initial = Result.success(it)
                                storageNotice = null
                                error = null
                                recoveryFeedback = R.string.bot_native_unknown_refreshed
                            }.onFailure {
                                storageNotice = nativeStoreErrorText(it, R.string.bot_native_store_unknown)
                            }
                        }
                    })
                }
            }
        }
        recoveryReview?.let { reviewed ->
            AlertDialog(onDismissRequest = { recoveryReview = null },
                title = { Text(stringResource(R.string.bot_native_recovery_title)) },
                text = { Text(stringResource(R.string.bot_native_recovery_confirm)) },
                confirmButton = { TextButton(enabled = !busy, onClick = {
                    recoveryReview = null
                    busy = true
                    recoveryAuthenticator.authenticate(getString(R.string.bot_native_recovery_title),
                        getString(R.string.bot_native_recovery_auth)) { authenticated ->
                        if (!authenticated) {
                            busy = false
                            recoveryFeedback = R.string.bot_native_recovery_auth_failed
                        } else scope.launch {
                            val outcome = withContext(Dispatchers.IO) {
                                runCatching {
                                    store.archiveDuplicateStage(reviewed)
                                    try { store.allForPairingEntry() } catch (failure: BotNativeStoreRecoveryRequired) { throw failure }
                                    catch (failure: Exception) { throw BotNativeStoreOutcomeUnknown(failure) }
                                }
                            }
                            busy = false
                            BotPushBootstrap.nativeChanged(this@BotNativeActivity)
                            outcome.onSuccess {
                                initial = Result.success(it)
                                storageNotice = null
                                error = null
                                recoveryFeedback = R.string.bot_native_recovery_done
                            }.onFailure {
                                storageNotice = nativeStoreErrorText(it, R.string.bot_native_store_recovery)
                                recoveryFeedback = if (storageNotice == R.string.bot_native_store_unknown) null
                                    else R.string.bot_native_recovery_unavailable
                            }
                        }
                    }
                }) { Text(stringResource(R.string.bot_native_recovery_archive)) } },
                dismissButton = { TextButton(enabled = !busy, onClick = { recoveryReview = null }) {
                    Text(stringResource(R.string.bot_services_cancel))
                } })
        }
        invite?.let { current ->
            AlertDialog(
                onDismissRequest = { if (!busy) invite = null },
                title = { Text(stringResource(R.string.bot_services_pair_confirm)) },
                text = { Text(current.origin) },
                confirmButton = { TextButton(enabled = !busy && initial.isSuccess && storageNotice == null, onClick = {
                    if (!busy) {
                        busy = true
                        error = null
                        val attempt = BotPairingAttempt(current)
                        scope.launch {
                            val result = withContext(Dispatchers.IO) {
                                runCatching {
                                    val label = (Build.MANUFACTURER + " " + Build.MODEL).trim().take(80)
                                    val pending = store.redeemAndAdd(current.origin) { attempt.redeem(label) }
                                    try {
                                        BotNativeApi(pending).bots()
                                    } catch (failure: Exception) {
                                        throw BotPairingValidationFailure(failure)
                                    }
                                    store.verify(pending) ?: throw IllegalStateException("connection changed")
                                }
                            }
                            busy = false
                            result.onSuccess {
                                BotPushBootstrap.nativeChanged(this@BotNativeActivity)
                                connected = it
                                invite = null
                                code = ""
                                link = ""
                            }.onFailure {
                                invite = null
                                if (nativeStoreNeedsRefresh(it) || it is BotPairingValidationFailure)
                                    BotPushBootstrap.nativeChanged(this@BotNativeActivity)
                                if (nativeStoreNeedsRefresh(it) || it is BotPairingFailure) { code = ""; link = "" }
                                error = if (it is BotPairingValidationFailure) R.string.bot_native_validation_pending
                                else if (nativeStoreFailure(it) != NativeStoreFailure.OTHER) nativeStoreErrorText(it, R.string.bot_native_failed)
                                else when ((it as? BotPairingFailure)?.kind) {
                                    BotPairingFailure.Kind.EXPIRED_OR_USED -> R.string.bot_native_expired
                                    BotPairingFailure.Kind.TLS, BotPairingFailure.Kind.UNAVAILABLE,
                                    BotPairingFailure.Kind.INVALID_RESPONSE, BotPairingFailure.Kind.RATE_LIMITED,
                                    BotPairingFailure.Kind.OTHER -> R.string.bot_native_store_unknown
                                    else -> R.string.bot_native_failed
                                }
                                if (error == R.string.bot_native_store_recovery || error == R.string.bot_native_store_unknown) {
                                    storageNotice = error
                                    code = ""
                                    link = ""
                                }
                            }
                        }
                    }
                }) { Text(stringResource(R.string.bot_services_connect)) } },
                dismissButton = { TextButton(enabled = !busy, onClick = { invite = null }) { Text(stringResource(R.string.bot_services_cancel)) } },
            )
        }
    }

    private fun nativeStoreErrorText(failure: Throwable, fallback: Int): Int = when (nativeStoreFailure(failure)) {
        NativeStoreFailure.RECOVERY -> R.string.bot_native_store_recovery
        NativeStoreFailure.UNKNOWN -> R.string.bot_native_store_unknown
        NativeStoreFailure.CAPACITY -> R.string.bot_native_store_capacity
        NativeStoreFailure.OTHER -> fallback
    }

    @Composable private fun PairingHeader(title: Int = R.string.bot_pair_title, onClose: () -> Unit) {
        val c = MikaTheme.colors
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
            Text(stringResource(title), color = c.ink, fontSize = 22.sp, fontWeight = FontWeight.Medium)
            Box(Modifier.size(48.dp).clip(CircleShape).background(c.surface).clickable(onClick = onClose), contentAlignment = Alignment.Center) {
                Icon(MikaIcons.Close, stringResource(R.string.bot_services_cancel), Modifier.size(22.dp), tint = c.ink)
            }
        }
    }

    @Composable private fun PairingField(label: String, value: String, onChange: (String) -> Unit) {
        val c = MikaTheme.colors
        BasicTextField(value, onChange, singleLine = true,
            textStyle = androidx.compose.ui.text.TextStyle(color = c.ink, fontSize = 18.sp),
            cursorBrush = SolidColor(c.accent),
            modifier = Modifier.fillMaxWidth().height(54.dp).semantics { contentDescription = label }
                .clip(RoundedCornerShape(18.dp)).background(c.surface).padding(horizontal = 18.dp, vertical = 15.dp),
            decorationBox = { inner -> Box { if (value.isEmpty()) Text(label, color = c.ink3, fontSize = 18.sp); inner() } })
    }

    @Composable private fun NativeChat(connection: BotNativeConnection, onBack: () -> Unit, onLogout: (BotNativeConnection) -> Unit) {
        val api = remember(connection.id) { BotNativeApi(connection) }
        val scope = rememberCoroutineScope()
        val handler = remember { Handler(Looper.getMainLooper()) }
        var bots by remember(connection.id) { mutableStateOf<JsonArray>(JsonArray(emptyList())) }
        var currentBot by remember(connection.id) { mutableStateOf<String?>(null) }
        var message by remember(connection.id) { mutableStateOf("") }
        var error by remember(connection.id) { mutableStateOf(false) }
        var busy by remember(connection.id) { mutableStateOf(false) }
        var refresh by remember(connection.id) { mutableIntStateOf(0) }
        var live by remember(connection.id) { mutableStateOf<List<BotLiveReply.Item>>(emptyList()) }
        var confirmLogout by remember(connection.id) { mutableStateOf(false) }
        var targetChecked by remember(connection.id) { mutableStateOf(false) }
        LaunchedEffect(api, refresh) {
            val result = withContext(Dispatchers.IO) { runCatching { api.bots() } }
            val tapIdentity = intent.getStringExtra(EXTRA_TAP_IDENTITY)
            if (tapIdentity != null) {
                val status = withContext(Dispatchers.IO) {
                    BotPushRuntime.verifyNativeTap?.invoke(connection.id, tapIdentity) ?: BotNativeTapStatus.RETRY
                }
                val local = BotPushServiceIdentity.nativeTapStatus(this@BotNativeActivity, connection.id, tapIdentity)
                val decision = BotNativeTapDecision.combine(local, status)
                if (decision == BotNativeTapStatus.REJECT) {
                    BotPushTapEntry.finishNative(this@BotNativeActivity, intent.getStringExtra(EXTRA_DELIVERY_KEY).orEmpty(), tapIdentity, false)
                    finish(); return@LaunchedEffect
                }
                if (decision != BotNativeTapStatus.VERIFIED) {
                    finish(); return@LaunchedEffect
                }
            }
            result.onSuccess {
                bots = it["bots"] as? JsonArray ?: JsonArray(emptyList()); error = false
                if (!targetChecked) {
                    targetChecked = true
                    val targetBot = intent.getStringExtra(EXTRA_BOT_ID)
                    val targetThread = intent.getStringExtra(EXTRA_THREAD_ID)
                    val matches = bots.any { value -> (value as? JsonObject)?.let { bot ->
                            BotNativePushNavigation.matches(connection.id, intent.getStringExtra(EXTRA_CONNECTION_ID), targetBot, targetThread,
                                (bot["id"] as? JsonPrimitive)?.contentOrNull, (bot["threadId"] as? JsonPrimitive)?.contentOrNull)
                        } == true }
                    if (tapIdentity != null) {
                        val delivery = intent.getStringExtra(EXTRA_DELIVERY_KEY).orEmpty()
                        if (!matches) {
                            BotPushTapEntry.finishNative(this@BotNativeActivity, delivery, tapIdentity, false)
                            finish(); return@LaunchedEffect
                        }
                        if (!BotPushTapEntry.finishNative(this@BotNativeActivity, delivery, tapIdentity, true)) {
                            finish(); return@LaunchedEffect
                        }
                        clearAcknowledgedTap(intent)
                    }
                    if (matches) currentBot = targetBot
                }
            }
                .onFailure { error = true }
        }
        if (confirmLogout) AlertDialog(onDismissRequest = { confirmLogout = false },
            title = { Text(stringResource(R.string.bot_services_logout)) },
            text = { Text(stringResource(R.string.bot_native_logout_help)) },
            confirmButton = { TextButton(onClick = { confirmLogout = false; onLogout(connection) }) { Text(stringResource(R.string.bot_services_logout)) } },
            dismissButton = { TextButton(onClick = { confirmLogout = false }) { Text(stringResource(R.string.bot_services_cancel)) } })
        DisposableEffect(api) {
            val updatePending = java.util.concurrent.atomic.AtomicBoolean(false)
            val update = Runnable { updatePending.set(false); refresh++ }
            var stopped = false
            var call: okhttp3.Call? = null
            val reconnect = object : Runnable {
                override fun run() {
                    if (stopped) return
                    call = api.events(onFrame = { frame ->
                        handler.post { live = BotLiveReply.update(live, frame) }
                        if (updatePending.compareAndSet(false, true)) handler.postDelayed(update, 300)
                    }, onClosed = { handler.postDelayed(this, 3000) })
                }
            }
            reconnect.run()
            onDispose { stopped = true; call?.cancel(); handler.removeCallbacks(update); handler.removeCallbacks(reconnect) }
        }
        val c = MikaTheme.colors
        val bot = bots.mapNotNull { it as? JsonObject }.firstOrNull { it["id"]?.jsonPrimitive?.contentOrNull == currentBot }
        Column(Modifier.fillMaxSize().background(c.bg).safeDrawingPadding()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Box(Modifier.size(36.dp).clip(CircleShape).background(c.surface).border(1.dp, c.hair, CircleShape)
                    .clickable { if (bot == null) onBack() else currentBot = null }, contentAlignment = Alignment.Center) {
                    Icon(MikaIcons.Back, stringResource(R.string.bot_native_back), Modifier.size(20.dp), tint = c.ink)
                }
                Text(bot?.get("name")?.jsonPrimitive?.contentOrNull ?: connection.origin,
                    Modifier.clip(CircleShape).background(c.surface).padding(horizontal = 14.dp, vertical = 6.dp),
                    style = BotUiType.Title15, color = c.ink, maxLines = 1)
                TextButton(onClick = { confirmLogout = true }) { Text(stringResource(R.string.bot_services_logout)) }
            }
            if (error) {
                Text(stringResource(R.string.bot_native_failed), Modifier.padding(horizontal = 20.dp), color = c.bad)
                TextButton(onClick = { refresh++ }) { Text(stringResource(R.string.bot_services_retry)) }
            }
            if (bot == null) {
                Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(20.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    bots.forEach { value ->
                        val item = value as? JsonObject ?: return@forEach
                        val id = item["id"]?.jsonPrimitive?.contentOrNull ?: return@forEach
                        val name = item["name"]?.jsonPrimitive?.contentOrNull ?: id
                        Text(name, Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(c.surface)
                            .clickable { currentBot = id }.padding(16.dp), style = BotUiType.Title15, color = c.ink)
                    }
                }
            } else {
                val messages = (bot["messages"] as? JsonArray).orEmpty()
                val thread = bot["threadId"]?.jsonPrimitive?.contentOrNull
                val color = bot["color"]?.jsonPrimitive?.contentOrNull
                val palette = listOf("green", "blue", "red", "orange", "purple", "cyan", "pink", "yellow", "teal", "coral", "silver", "pearl")
                    .indexOf(color).takeIf { it >= 0 } ?: 1
                val storedItems = messages.mapNotNull { (it as? JsonObject)?.get("itemId") as? JsonPrimitive }.mapNotNull { it.contentOrNull }.toSet()
                val scroll = rememberScrollState()
                LaunchedEffect(currentBot) {
                    var previousMax = 0
                    snapshotFlow { scroll.maxValue }.collect { maximum ->
                        if (previousMax == 0 || scroll.value >= previousMax - 10) scroll.scrollTo(maximum)
                        previousMax = maximum
                    }
                }
                Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(scroll).padding(horizontal = 20.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    messages.forEach { value ->
                        val obj = value as? JsonObject ?: return@forEach
                        val text = obj["text"]?.jsonPrimitive?.contentOrNull ?: return@forEach
                        NativeMessage(text, obj["role"]?.jsonPrimitive?.contentOrNull == "user", palette = palette)
                    }
                    live.filter { it.thread == thread && it.item !in storedItems }.forEach { NativeMessage(it.text, false, streaming = true) }
                    Spacer(Modifier.height(8.dp))
                }
                val send: () -> Unit = {
                val id = bot["id"]?.jsonPrimitive?.contentOrNull
                if (id != null && thread != null) {
                    val sent = message
                    busy = true
                    scope.launch {
                        val result = withContext(Dispatchers.IO) { runCatching { api.send(id, thread, sent) } }
                        busy = false
                        result.onSuccess { if (message == sent) message = ""; refresh++ }.onFailure { error = true }
                    }
                } else error = true
                }
                Row(Modifier.fillMaxWidth().background(c.bg).imePadding().padding(horizontal = 20.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    BasicTextField(message, { message = it.take(10000) }, Modifier.weight(1f).clip(CircleShape).background(c.surface)
                        .padding(horizontal = 16.dp, vertical = 12.dp), textStyle = BotUiType.Message.copy(color = c.ink),
                        cursorBrush = SolidColor(c.accent), decorationBox = { inner ->
                            Box { if (message.isEmpty()) Text(stringResource(R.string.bot_native_message), color = c.ink3, style = BotUiType.Message); inner() }
                        })
                    Box(Modifier.size(40.dp).clip(CircleShape).background(if (!busy && message.isNotBlank()) c.accent else c.surface)
                        .clickable(enabled = !busy && message.isNotBlank(), onClick = send), contentAlignment = Alignment.Center) {
                        Icon(MikaIcons.Up, stringResource(R.string.bot_native_send), Modifier.size(20.dp), tint = c.ink)
                    }
                }
            }
        }
    }

    @Composable private fun NativeMessage(text: String, fromUser: Boolean, streaming: Boolean = false, palette: Int = 1) {
        val c = MikaTheme.colors
        val shape = RoundedCornerShape(22.dp)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = if (fromUser) Arrangement.End else Arrangement.Start) {
            if (fromUser) {
                val bubble = BotUiBubblePalette[palette]
                Box(Modifier.hugAtMost().background(CornerGradient(Color(bubble.background), Color(bubble.deep)), shape)
                    .padding(horizontal = 16.dp, vertical = 10.dp)) {
                    Text(text, style = BotUiType.Message, color = Color(bubble.ink))
                }
            } else {
                Box(Modifier.hugAtMost().background(c.surface, shape).padding(horizontal = 16.dp, vertical = 10.dp)) {
                    MarkdownText(text, BotUiType.Message.copy(color = c.ink), streaming = streaming)
                }
            }
        }
    }

    companion object {
        private const val EXTRA_CONNECTION_ID = "native_connection_id"
        private const val EXTRA_BOT_ID = "native_bot_id"
        private const val EXTRA_THREAD_ID = "native_thread_id"
        private const val EXTRA_TAP_IDENTITY = "native_tap_identity"
        private const val EXTRA_DELIVERY_KEY = "native_tap_delivery_key"
        internal fun recoveryEntryAllowed(intent: Intent): Boolean =
            intent.getBooleanExtra(BotServicesActivity.EXTRA_NATIVE_RECOVERY_ONLY, false) &&
                listOf(EXTRA_CONNECTION_ID, EXTRA_BOT_ID, EXTRA_THREAD_ID, EXTRA_TAP_IDENTITY, EXTRA_DELIVERY_KEY)
                    .all { intent.getStringExtra(it) == null }

        internal fun invalidTapIntent(intent: Intent): Boolean {
            val identity = intent.getStringExtra(EXTRA_TAP_IDENTITY)
            val hasTarget = intent.getStringExtra(EXTRA_BOT_ID) != null || intent.getStringExtra(EXTRA_THREAD_ID) != null
            return (hasTarget && identity == null) || (identity != null && intent.getStringExtra(EXTRA_DELIVERY_KEY) == null)
        }
        // A handled target is one-shot: leave no unauthenticated deep-link extras for recreation.
        internal fun clearAcknowledgedTap(intent: Intent) {
            intent.removeExtra(EXTRA_BOT_ID)
            intent.removeExtra(EXTRA_THREAD_ID)
            intent.removeExtra(EXTRA_TAP_IDENTITY)
            intent.removeExtra(EXTRA_DELIVERY_KEY)
        }
        fun intent(context: Context, connectionId: String? = null, botId: String? = null, threadId: String? = null,
            tapIdentity: String? = null, deliveryKey: String? = null) = Intent(context, BotNativeActivity::class.java)
            .putExtra(EXTRA_CONNECTION_ID, connectionId).putExtra(EXTRA_BOT_ID, botId).putExtra(EXTRA_THREAD_ID, threadId)
            .putExtra(EXTRA_TAP_IDENTITY, tapIdentity).putExtra(EXTRA_DELIVERY_KEY, deliveryKey)
    }
}
