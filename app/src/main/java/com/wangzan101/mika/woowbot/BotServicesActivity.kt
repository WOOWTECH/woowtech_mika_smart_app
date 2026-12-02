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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.Icon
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import com.wangzan101.mika.i18n.AppLanguage
import com.wangzan101.mika.settings.PlayTransportPolicy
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
        if (startAdding) { startActivity(if (BuildConfig.PLAY_EDITION) webEntryIntent(this) else BotNativeActivity.intent(this)); finish(); return }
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
                }, onNative = { startActivity(if (BuildConfig.PLAY_EDITION) webEntryIntent(this) else BotNativeActivity.intent(this)) },
                    nativeServices = nativeServices, nativeStorageError = nativeStorageError,
                    onNativeOpen = { startActivity(if (BuildConfig.PLAY_EDITION) webEntryIntent(this, nativeId = it) else BotNativeActivity.intent(this, it)) },
                    onNativeRecovery = { startActivity(nativeRecoveryIntent(this)) })
            }
        }
    }
    companion object {
        const val EXTRA_ADD = "add"
        internal const val EXTRA_NATIVE_RECOVERY_ONLY = "native_recovery_only"
        internal fun nativeRecoveryIntent(context: Context) = BotNativeActivity.intent(context).apply {
            if (BuildConfig.PLAY_EDITION) putExtra(EXTRA_NATIVE_RECOVERY_ONLY, true)
        }
        fun intent(context: Context) = Intent(context, BotServicesActivity::class.java)
        internal fun webEntryIntent(context: Context, nativeId: String? = null, serviceId: String? = null): Intent =
            Intent().setClassName(context, "com.wangzan101.mika.woowbot.BotWebEntryActivity").apply {
                if (nativeId != null) putExtra("web.native", nativeId)
                if (serviceId != null) putExtra("web.service", serviceId)
            }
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
    nativeStorageError: Boolean = false, onNativeOpen: ((String) -> Unit)? = null,
    onNativeRecovery: (() -> Unit)? = null) {
    val state by registry.state.collectAsState()
    val supported = remember { BotServices.supportsIsolation() }
    var adding by remember { mutableStateOf(startAdding) }
    var error by remember { mutableStateOf(false) }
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
            if (BuildConfig.FLAVOR == "woowtech" && (onNativeRecovery ?: onNative) != null)
                BotUiPillButton(stringResource(R.string.bot_native_recovery_review), onClick = (onNativeRecovery ?: onNative)!!)
        }
        if (onNativeOpen != null) nativeServices.forEach { (id, origin) ->
            BotUiHomeRow(title = origin, icon = MikaIcons.Link, onClick = { onNativeOpen(id) },
                trailing = { Icon(MikaIcons.Chevron, null, Modifier.size(18.dp), tint = c.ink3) })
        }
        if (state.services.isNotEmpty()) {
            state.services.forEach { service ->
                BotUiHomeRow(
                    title = service.name,
                    subtitle = if (service.enabled) service.origin else service.origin + "\n" + stringResource(R.string.bot_services_disconnected),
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
        BotUiPillButton(stringResource(R.string.bot_services_add), onClick = { if (onNative != null) onNative() else adding = true }, icon = MikaIcons.Plus,
            enabled = state.services.size < BotServiceRegistry.MAX_SERVICES)
    }
    if (adding) AddServiceDialog(registry) { adding = false }
}

/** A dialog on the website's popover surface (the theme gives it the menu colour and radius). */
@Composable
private fun AddServiceDialog(registry: BotServiceRegistry, onDone: () -> Unit) {
    var name by remember { mutableStateOf("") }
    var address by remember { mutableStateOf("") }
    var lan by remember { mutableStateOf(false) }
    var invalid by remember { mutableStateOf(false) }
    val c = MikaTheme.colors
    AlertDialog(
        onDismissRequest = onDone,
        // At most 420 dp wide on a tablet, like every dialog (iOS parity k8); it sat almost as wide as the 580 dp sheet behind it.
        modifier = Modifier.widthIn(max = Adaptive.DialogMax),
        title = { Text(stringResource(R.string.bot_services_add), fontSize = 19.sp, lineHeight = 26.sp, fontWeight = FontWeight.SemiBold) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                BotUiTextField(stringResource(R.string.bot_services_name), name, { name = it.take(80) })
                BotUiTextField(stringResource(R.string.bot_services_address), address, { address = it.take(BotOrigin.MAX_URL) }, keyboardType = KeyboardType.Uri)
                // WOOWTECH Play (owner 2026-11-29): HTTPS only in a Play edition, so no trusted-LAN HTTP option there.
                val httpsOnly = PlayTransportPolicy.enabled
                if (!httpsOnly) Row(Modifier.clip(RoundedCornerShape(8.dp)).clickable { lan = !lan }, verticalAlignment = Alignment.Top) {
                    Checkbox(lan, { lan = it })
                    Text(stringResource(R.string.bot_services_lan_opt_in), Modifier.padding(top = 12.dp, end = 4.dp), color = c.ink2, fontSize = 13.sp, lineHeight = 18.sp)
                }
                if (invalid) Text(stringResource(if (httpsOnly) R.string.bot_services_invalid_https else R.string.bot_services_invalid),
                    color = c.bad, fontSize = 13.sp, lineHeight = 18.sp)
            }
        },
        confirmButton = {
            // The pill keeps its own size and look inside the dialog's capsule (MikaDialog gives the slot the capsule's size).
            Box(contentAlignment = Alignment.Center) {
                BotUiPillButton(stringResource(R.string.bot_services_add), primary = true, fill = false, onClick = {
                    runCatching { registry.add(name, address, lan) }.onSuccess { onDone() }.onFailure { invalid = true }
                })
            }
        },
        dismissButton = { TextButton(onClick = onDone) { Text(stringResource(R.string.bot_services_cancel), color = c.ink2) } },
    )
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
