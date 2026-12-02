package com.wangzan101.mika.woowbot

import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Checkbox
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import com.wangzan101.mika.i18n.AppLanguage
import com.wangzan101.mika.ui.BotUiHomeRow
import com.wangzan101.mika.ui.BotUiPillButton
import com.wangzan101.mika.ui.BotUiSectionLabel
import com.wangzan101.mika.ui.BotUiSheet
import com.wangzan101.mika.ui.BotUiTextField
import com.wangzan101.mika.ui.components.Adaptive
import com.wangzan101.mika.ui.theme.MikaIcons
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.theme.appearanceDark
import com.wangzan101.mika.ui.theme.systemBarsFor

/** Translucent host ([R.style.Theme_Mika_Sheet]): the sheet rises over whatever opened it and finishes after its exit motion. */
class BotServicesActivity : ComponentActivity() {
    private var nativeServices by mutableStateOf<List<Pair<String, String>>>(emptyList())
    private var nativeStorageError by mutableStateOf(false)

    override fun attachBaseContext(newBase: Context) = super.attachBaseContext(AppLanguage.wrap(newBase))
    override fun onResume() {
        super.onResume()
        if (!BuildConfig.WOOWTECHBOT_ENABLED) return
        runCatching { BotNativeStore(this).visible().map { it.id to it.origin } }
            .onSuccess { nativeServices = it; nativeStorageError = false }
            .onFailure { nativeServices = emptyList(); nativeStorageError = true }
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!BuildConfig.WOOWTECHBOT_ENABLED) { finish(); return }
        val startAdding = intent.getBooleanExtra(EXTRA_ADD, false)
        setContent {
            val dark = appearanceDark()
            SideEffect { systemBarsFor(dark) }
            MikaTheme(dark = dark) {
                val registry = remember { runCatching { BotServices.registry(this) }.getOrNull() }
                if (registry == null) BotUnavailableScreen(R.string.bot_services_storage_error) { finish() }
                else BotServicesScreen(registry, onLocal = { finish() }, onOpen = {
                    startActivity(BotServiceActivity.intent(this, it))
                    finish()
                }, onClose = { finish() }, onManage = {
                    startActivity(BotServiceActivity.intent(this, it).putExtra(BotServiceActivity.EXTRA_MANAGE, true)); finish()
                }, startAdding = startAdding, onNative = { startActivity(BotNativeActivity.recoveryIntent(this)) },
                    nativeServices = nativeServices, nativeStorageError = nativeStorageError,
                    onPair = { service, url ->
                        BotServiceActivity.openPairing(this, service, url); finish()
                    }, onScan = { result -> scanPairing(result) })
            }
        }
    }
    private fun scanPairing(result: (String?) -> Unit) {
        runCatching { BotQrScanner.create().scan(this, result) { result(null) } }.onFailure { result(null) }
    }
    companion object {
        const val EXTRA_ADD = "add"
        fun intent(context: Context) = Intent(context, BotServicesActivity::class.java)
    }
}

/**
 * The assistant and service switcher, as a bottom sheet in the website's settings style. Opening a service does not claim it has
 * authenticated; [onClose] runs after the sheet's exit motion.
 */
@Composable
fun BotServicesScreen(registry: BotServiceRegistry, onLocal: () -> Unit, onOpen: (String) -> Unit,
    onClose: () -> Unit = onLocal, selectedId: String? = null, onManage: (String) -> Unit = onOpen, startAdding: Boolean = false,
    onNative: (() -> Unit)? = null, nativeServices: List<Pair<String, String>> = emptyList(),
    nativeStorageError: Boolean = false,
    onPair: (String, String) -> Unit = { _, _ -> }, onScan: (((String?) -> Unit) -> Unit)? = null) {
    val state by registry.state.collectAsState()
    val supported = remember { BotServices.supportsIsolation() }
    var adding by remember { mutableStateOf(startAdding) }
    var error by remember { mutableStateOf(false) }
    var nativeSetup by remember { mutableStateOf<Pair<String, String>?>(null) }
    LaunchedEffect(registry) { runCatching { BotServices.cleanRetired(registry) }.onFailure { error = true } }
    BotUiSheet(stringResource(R.string.bot_ui_services), onDismissRequest = onClose, settingsHome = true) {
        val c = MikaTheme.colors
        Text(stringResource(R.string.bot_workspace_hint), Modifier.padding(horizontal = 8.dp), color = c.ink2, fontSize = 14.sp, lineHeight = 20.sp)
        BotUiSectionLabel(stringResource(R.string.bot_workspace_device))
        BotUiHomeRow(
            title = stringResource(R.string.app_name), subtitle = stringResource(R.string.bot_workspace_local_detail),
            icon = MikaIcons.Chats, onClick = onLocal,
            trailing = {
                Icon(if (selectedId == null) MikaIcons.Check else MikaIcons.Chevron,
                    if (selectedId == null) stringResource(R.string.bot_ui_selected) else null, Modifier.size(18.dp), tint = if (selectedId == null) c.ink else c.ink3)
            },
        )
        BotUiSectionLabel(stringResource(R.string.bot_services_title))
        if (!supported) Text(stringResource(R.string.bot_services_unsupported), Modifier.padding(horizontal = 8.dp), color = c.bad, fontSize = 13.sp, lineHeight = 18.sp)
        if (error) Text(stringResource(R.string.bot_services_action_error), Modifier.padding(horizontal = 8.dp), color = c.bad, fontSize = 13.sp, lineHeight = 18.sp)
        if (nativeStorageError) {
            Text(stringResource(R.string.bot_services_storage_error), Modifier.padding(horizontal = 8.dp), color = c.bad, fontSize = 13.sp, lineHeight = 18.sp)
            if (onNative != null) BotUiPillButton(stringResource(R.string.bot_native_recovery_review), onClick = onNative)
        }
        nativeServices.filter { native -> state.services.none { it.nativeConnectionId == native.first } }.forEach { native ->
            BotUiHomeRow(title = native.second + " · " + native.first.takeLast(6), subtitle = stringResource(R.string.bot_web_native_unconfigured),
                icon = MikaIcons.Link, enabled = supported && state.services.size < BotServiceRegistry.MAX_SERVICES,
                onClick = { nativeSetup = native },
                trailing = { Icon(MikaIcons.Chevron, null, Modifier.size(18.dp), tint = c.ink3) })
        }
        if (state.services.isNotEmpty()) {
            state.services.forEach { service ->
                BotUiHomeRow(
                    title = service.name,
                    subtitle = service.origin + "\n" + stringResource(if (service.enabled) R.string.bot_services_ready else R.string.bot_services_disconnected),
                    icon = MikaIcons.Link, enabled = supported,
                    onClick = { runCatching { registry.setEnabled(service.id, true); onOpen(service.id) }.onFailure { error = true } },
                    trailing = {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            if (selectedId == service.id) Icon(MikaIcons.Check, stringResource(R.string.bot_ui_selected), Modifier.size(18.dp), tint = c.ink)
                            Box(Modifier.size(48.dp).clip(CircleShape).clickable(enabled = supported) { onManage(service.id) }, contentAlignment = Alignment.Center) {
                                Icon(MikaIcons.More, stringResource(R.string.bot_services_manage_session), Modifier.size(16.dp), tint = c.ink2)
                            }
                        }
                    },
                )
            }
        }
        BotUiPillButton(stringResource(R.string.bot_services_add), onClick = { adding = true }, icon = MikaIcons.Plus,
            modifier = Modifier.testTag("bot_services_add"),
            enabled = supported && state.services.size < BotServiceRegistry.MAX_SERVICES)
    }
    if (adding || nativeSetup != null) WebSetupDialog(registry, nativeSetup, onScan,
        onDone = { adding = false; nativeSetup = null }, onOpen = onOpen, onPair = onPair)
}

/** A fresh invitation is held in memory only; the confirmation shows its origin, never its code. */
@Composable
internal fun WebSetupDialog(registry: BotServiceRegistry, native: Pair<String, String>?,
    onScan: (((String?) -> Unit) -> Unit)?, onDone: () -> Unit, onOpen: (String) -> Unit,
    onPair: (String, String) -> Unit, existing: BotService? = null) {
    var address by remember { mutableStateOf(existing?.origin ?: native?.second.orEmpty()) }
    var name by remember { mutableStateOf("") }
    var link by remember { mutableStateOf("") }
    var invalid by remember { mutableStateOf(false) }
    var lan by remember { mutableStateOf(false) }
    var confirmation by remember { mutableStateOf<Pair<String, String?>?>(null) }
    var busy by remember { mutableStateOf(false) }
    var created by remember { mutableStateOf<BotService?>(null) }
    val c = MikaTheme.colors
    fun preparePairing() {
        runCatching {
            val raw = link.trim()
            val origin = BotWebPairing.origin(raw)
            require((existing?.origin ?: native?.second ?: origin.value) == origin.value)
            origin.value to BotPairingQr.validate(raw, origin)
        }.onSuccess { confirmation = it; link = "" }.onFailure { invalid = true }
    }
    if (confirmation == null) AlertDialog(
        onDismissRequest = { link = ""; onDone() }, modifier = Modifier.widthIn(max = Adaptive.DialogMax),
        title = { Text(stringResource(R.string.bot_web_setup_title)) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (native != null) Text(stringResource(R.string.bot_web_native_explain), color = c.ink2)
                if (existing == null) BotUiTextField(stringResource(R.string.bot_services_name), name, { name = it.take(80) })
                Text(stringResource(R.string.bot_web_pair_help), color = c.ink2)
                val linkLabel = stringResource(R.string.bot_web_pair_link)
                OutlinedTextField(value = link, onValueChange = { link = it.take(BotOrigin.MAX_URL); invalid = false },
                    modifier = Modifier.semantics { contentDescription = linkLabel },
                    label = { Text(linkLabel) }, singleLine = true,
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, autoCorrectEnabled = false))
                if (onScan != null) BotUiPillButton(stringResource(R.string.bot_services_scan_qr), enabled = !busy, onClick = {
                    busy = true
                    onScan { raw -> busy = false; if (raw != null) { link = raw.take(BotOrigin.MAX_URL); invalid = false } }
                })
                BotUiPillButton(stringResource(R.string.bot_web_pair_continue), enabled = link.isNotBlank() && !busy, onClick = { preparePairing() })
                Text(stringResource(R.string.bot_web_email_help), color = c.ink2)
                if (native == null && existing == null) BotUiTextField(stringResource(R.string.bot_services_address), address, { address = it.take(BotOrigin.MAX_URL); invalid = false }, keyboardType = KeyboardType.Uri)
                else Text(address, color = c.ink2)
                if (native == null && existing == null) Row(verticalAlignment = Alignment.Top) {
                    Checkbox(lan, { lan = it })
                    Text(stringResource(R.string.bot_services_lan_opt_in), Modifier.padding(top = 12.dp), color = c.ink2)
                }
                BotUiPillButton(stringResource(R.string.bot_web_email_open), enabled = !busy, onClick = {
                    runCatching { BotOrigin.parse(address, lan || existing?.allowHttpLan == true).value }.onSuccess { confirmation = it to null }.onFailure { invalid = true }
                })
                if (invalid) Text(stringResource(R.string.bot_web_setup_invalid), color = c.bad)
            }
        }, confirmButton = {},
        dismissButton = { TextButton(onClick = { link = ""; onDone() }) { Text(stringResource(R.string.bot_services_cancel)) } },
    )
    confirmation?.let { (origin, url) ->
        AlertDialog(onDismissRequest = { confirmation = null },
            title = { Text(stringResource(R.string.bot_services_pair_confirm)) },
            text = { Text(origin + "\n\n" + stringResource(if (url == null) R.string.bot_web_email_confirm else R.string.bot_web_pair_confirm)) },
            confirmButton = { TextButton(enabled = !busy, onClick = {
                busy = true
                // Drop the invitation before launching; neither registry nor intent stores it.
                confirmation = null
                runCatching {
                    val service = (existing ?: created)?.also { require(it.origin == origin && registry.find(it.id) != null) }
                        ?: run {
                            val defaultName = generateSequence(1) { it + 1 }.map { number ->
                                val suffix = " #$number"
                                origin.take(80 - suffix.length) + suffix
                            }.first { candidate -> registry.state.value.services.none { it.name == candidate } }
                            val chosenName = name.ifBlank { defaultName }
                            (if (native == null) registry.add(chosenName, origin, allowHttpLan = lan)
                                else registry.webForNative(native.first, origin, chosenName)).also { created = it }
                        }
                    if (!service.enabled) registry.setEnabled(service.id, true)
                    if (url == null) onOpen(service.id) else onPair(service.id, url)
                    onDone()
                }.onFailure { busy = false; invalid = true }
            }) { Text(stringResource(R.string.bot_services_open)) } },
            dismissButton = { TextButton(onClick = { confirmation = null }) { Text(stringResource(R.string.bot_services_cancel)) } })
    }
}

/** A message and the way back to the local assistant, on the page colour with the app's pill button. */
@Composable
internal fun BotUnavailableScreen(message: Int, onBack: () -> Unit) {
    val c = MikaTheme.colors
    Surface(Modifier.fillMaxSize(), color = c.bg) {
        Column(Modifier.safeDrawingPadding().padding(24.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Text(stringResource(message), color = c.ink, fontSize = 16.sp, lineHeight = 24.sp)
            BotUiPillButton(stringResource(R.string.bot_services_local), onClick = onBack, primary = true, fill = false)
        }
    }
}
