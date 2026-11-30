package com.wangzan101.mika.woowbot

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import com.wangzan101.mika.i18n.AppLanguage
import com.wangzan101.mika.ui.BotUiPillButton
import com.wangzan101.mika.ui.BotUiTextField
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.theme.appearanceDark
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.*

/** An independent native session; it never loads the pairing page or installs a WebView cookie. */
class BotNativeActivity : ComponentActivity() {
    override fun attachBaseContext(newBase: Context) = super.attachBaseContext(AppLanguage.wrap(newBase))
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!BuildConfig.WOOWTECHBOT_ENABLED) { finish(); return }
        // Pairing secrets must not end up in Android's task snapshots.
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        setContent { MikaTheme(dark = appearanceDark()) { Screen() } }
    }

    @Composable private fun Screen() {
        val scope = rememberCoroutineScope()
        val store = remember { BotNativeStore(this) }
        val initial = remember { runCatching { store.all() } }
        var entries by remember { mutableStateOf(initial.getOrDefault(emptyList())) }
        var selected by remember { mutableStateOf<BotNativeConnection?>(null) }
        var invite by remember { mutableStateOf<BotPairingInvite?>(null) }
        var address by remember { mutableStateOf("") }
        var code by remember { mutableStateOf("") }
        var error by remember { mutableStateOf<Int?>(if (initial.isFailure) R.string.bot_services_storage_error else null) }
        var busy by remember { mutableStateOf(false) }
        var scanning by remember { mutableStateOf(false) }
        val c = MikaTheme.colors
        Column(Modifier.fillMaxSize().safeDrawingPadding().verticalScroll(rememberScrollState()).padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Text(stringResource(R.string.bot_native_title), color = c.ink)
            if (selected == null) {
                entries.forEach { entry ->
                    Text(entry.origin, Modifier.fillMaxWidth().clickable { selected = entry }.padding(12.dp), color = c.ink)
                }
                BotUiPillButton(stringResource(R.string.bot_services_scan_qr), enabled = initial.isSuccess && !busy && !scanning, onClick = {
                    scanning = true
                    runCatching { BotQrScanner.create().scan(this@BotNativeActivity, { raw ->
                        scanning = false
                        if (!isDestroyed && raw != null) {
                            invite = runCatching { BotPairingInvite.qr(raw) }.getOrNull()
                            error = if (invite == null) R.string.bot_native_invalid else null
                        }
                    }, { scanning = false; error = R.string.bot_services_qr_failed }) }
                        .onFailure { scanning = false; error = R.string.bot_services_qr_failed }
                })
                Text(stringResource(R.string.bot_native_manual), color = c.ink)
                BotUiTextField(stringResource(R.string.bot_services_address), address, { address = it.take(BotOrigin.MAX_URL) })
                BotUiTextField(stringResource(R.string.bot_native_code), code, { code = it.take(256) })
                BotUiPillButton(stringResource(R.string.bot_native_continue), enabled = initial.isSuccess && !busy, onClick = {
                    invite = runCatching { BotPairingInvite.manual(address, code) }.getOrNull()
                    error = if (invite == null) R.string.bot_native_invalid else null
                })
            } else {
                NativeChat(selected!!, onBack = { selected = null })
            }
            error?.let { Text(stringResource(it), color = c.bad) }
        }
        invite?.let { current ->
            AlertDialog(
                onDismissRequest = { if (!busy) invite = null },
                title = { Text(stringResource(R.string.bot_services_pair_confirm)) },
                text = { Text(current.origin) },
                confirmButton = { TextButton(enabled = !busy, onClick = {
                    if (!busy) {
                        busy = true
                        error = null
                        val attempt = BotPairingAttempt(current)
                        scope.launch {
                            val result = withContext(Dispatchers.IO) {
                                runCatching {
                                    val label = (Build.MANUFACTURER + " " + Build.MODEL).trim().take(80)
                                    val session = attempt.redeem(label)
                                    store.add(current.origin, session)
                                }
                            }
                            busy = false
                            result.onSuccess {
                                entries = runCatching { store.all() }.getOrDefault(entries)
                                selected = it
                                invite = null
                                code = ""
                            }.onFailure {
                                invite = null
                                error = when ((it as? BotPairingFailure)?.kind) {
                                    BotPairingFailure.Kind.EXPIRED_OR_USED -> R.string.bot_native_expired
                                    BotPairingFailure.Kind.TLS -> R.string.bot_services_tls_error
                                    else -> R.string.bot_native_failed
                                }
                            }
                        }
                    }
                }) { Text(stringResource(R.string.bot_services_connect)) } },
                dismissButton = { TextButton(enabled = !busy, onClick = { invite = null }) { Text(stringResource(R.string.bot_services_cancel)) } },
            )
        }
    }

    @Composable private fun NativeChat(connection: BotNativeConnection, onBack: () -> Unit) {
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
        LaunchedEffect(api, refresh) {
            val result = withContext(Dispatchers.IO) { runCatching { api.bots() } }
            result.onSuccess { bots = it["bots"] as? JsonArray ?: JsonArray(emptyList()); error = false }
                .onFailure { error = true }
        }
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
        TextButton(onClick = onBack) { Text(stringResource(R.string.bot_native_back)) }
        Text(connection.origin, color = c.ink2)
        if (error) {
            Text(stringResource(R.string.bot_native_failed), color = c.bad)
            TextButton(onClick = { refresh++ }) { Text(stringResource(R.string.bot_services_retry)) }
        }
        bots.forEach { value ->
            val bot = value as? JsonObject ?: return@forEach
            val id = bot["id"]?.jsonPrimitive?.contentOrNull ?: return@forEach
            val name = bot["name"]?.jsonPrimitive?.contentOrNull ?: id
            Text(name, Modifier.fillMaxWidth().clickable { currentBot = id }.padding(12.dp), color = c.ink)
        }
        val bot = bots.mapNotNull { it as? JsonObject }.firstOrNull { it["id"]?.jsonPrimitive?.contentOrNull == currentBot }
        if (bot != null) {
            val messages = (bot["messages"] as? JsonArray).orEmpty()
            messages.forEach { value ->
                val obj = value as? JsonObject ?: return@forEach
                val text = obj["text"]?.jsonPrimitive?.contentOrNull ?: return@forEach
                Text(text, Modifier.fillMaxWidth().padding(vertical = 6.dp), color = c.ink)
            }
            val thread = bot["threadId"]?.jsonPrimitive?.contentOrNull
            val storedItems = messages.mapNotNull { (it as? JsonObject)?.get("itemId") as? JsonPrimitive }.mapNotNull { it.contentOrNull }.toSet()
            live.filter { it.thread == thread && it.item !in storedItems }.forEach {
                Text(it.text, Modifier.fillMaxWidth().padding(vertical = 6.dp), color = c.ink)
            }
            BotUiTextField(stringResource(R.string.bot_native_message), message, { message = it.take(10000) })
            BotUiPillButton(stringResource(R.string.bot_native_send), enabled = !busy && message.isNotBlank(), onClick = {
                val id = bot["id"]?.jsonPrimitive?.contentOrNull
                val thread = bot["threadId"]?.jsonPrimitive?.contentOrNull
                if (id != null && thread != null) {
                    val sent = message
                    busy = true
                    scope.launch {
                        val result = withContext(Dispatchers.IO) { runCatching { api.send(id, thread, sent) } }
                        busy = false
                        result.onSuccess { if (message == sent) message = ""; refresh++ }.onFailure { error = true }
                    }
                } else error = true
            })
        }
    }

    companion object { fun intent(context: Context) = Intent(context, BotNativeActivity::class.java) }
}
