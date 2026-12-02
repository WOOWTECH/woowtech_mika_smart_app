package com.wangzan101.mika.woowbot

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import com.wangzan101.mika.i18n.AppLanguage
import com.wangzan101.mika.ui.BotUiPillButton
import com.wangzan101.mika.ui.BotUiTextField
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.theme.appearanceDark

/** Explicit web login entry. Pairing secrets are never handed to native pairing APIs. */
class BotWebEntryActivity : ComponentActivity() {
    override fun attachBaseContext(newBase: Context) = super.attachBaseContext(AppLanguage.wrap(newBase))
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!BuildConfig.PLAY_EDITION || !BuildConfig.WOOWTECHBOT_ENABLED) { finish(); return }
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        setContent { MikaTheme(dark = appearanceDark()) { Entry() } }
    }

    @Composable private fun Entry() {
        val registry = remember { runCatching { BotServices.registry(this) }.getOrNull() }
        val nativeId = intent.getStringExtra(EXTRA_NATIVE)
        val fixedId = intent.getStringExtra(EXTRA_SERVICE)
        val native = remember(nativeId) { runCatching { BotNativeStore(this).visible().singleOrNull { it.id == nativeId } }.getOrNull() }
        val fixed = remember(fixedId) { registry?.find(fixedId.orEmpty()) }
        if (registry == null || (nativeId != null && native == null) || (fixedId != null && fixed == null)) {
            BotUnavailableScreen(R.string.bot_services_storage_error) { finish() }; return
        }
        val state by registry.state.collectAsState()
        val lockedOrigin = native?.origin ?: fixed?.origin
        var address by remember { mutableStateOf(lockedOrigin.orEmpty()) }
        var code by remember { mutableStateOf("") }
        var link by remember { mutableStateOf("") }
        var pending by remember { mutableStateOf<BotWebPairing?>(null) }
        var error by remember { mutableStateOf<Int?>(null) }
        var busy by remember { mutableStateOf(false) }
        var stagedServiceId by rememberSaveable { mutableStateOf<String?>(null) }
        fun open(origin: String, pairing: BotWebPairing?, existing: BotService? = null) {
            if (busy) return
            busy = true
            val result = runCatching {
                check(BotServices.supportsIsolation())
                val canonical = BotOrigin.parse(origin).value
                require(lockedOrigin == null || canonical == lockedOrigin)
                val service = existing ?: fixed
                    ?: stagedServiceId?.let { registry.find(it)?.takeIf { saved -> saved.origin == canonical } }
                    ?: registry.add(java.net.URI(canonical).host.take(80), canonical).also { stagedServiceId = it.id }
                require(service.origin == canonical)
                if (!service.enabled) registry.setEnabled(service.id, true)
                if (pairing != null) {
                    pairing.targetFor(service.policy)
                    BotWebPairingHandoff.put(service.id, pairing)
                }
                startActivity(BotServiceActivity.intent(this, service.id).apply {
                    if (pairing != null) putExtra(BotServiceActivity.EXTRA_WEB_PAIR, true)
                })
                finish()
            }
            if (result.isFailure) {
                // Clear any unconsumed code even if activity launch failed.
                BotWebPairingHandoff.clear()
                error = if (!BotServices.supportsIsolation()) R.string.bot_services_unsupported else R.string.bot_services_action_error
                busy = false
            }
        }
        fun accept(pairing: BotWebPairing?) {
            link = ""; code = ""
            pending = pairing?.takeIf { lockedOrigin == null || it.origin == lockedOrigin }
            error = if (pending == null) R.string.bot_services_qr_invalid else null
        }
        Column(Modifier.fillMaxSize().safeDrawingPadding().verticalScroll(rememberScrollState()).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Text(stringResource(R.string.bot_web_entry_title), style = androidx.compose.material3.MaterialTheme.typography.headlineSmall)
            Text(stringResource(R.string.bot_web_entry_notice))
            if (native != null) Text(stringResource(R.string.bot_web_native_notice, native.origin))
            if (lockedOrigin != null) Text(lockedOrigin) else {
                BotUiTextField(stringResource(R.string.bot_services_address), address, { address = it.take(BotOrigin.MAX_URL) })
            }
            Text(stringResource(R.string.bot_web_email_title), style = androidx.compose.material3.MaterialTheme.typography.titleMedium)
            Text(stringResource(R.string.bot_web_email_help))
            BotUiPillButton(stringResource(if (native != null) R.string.bot_web_email_new_profile else R.string.bot_web_email_open), enabled = !busy, onClick = {
                val origin = runCatching { BotOrigin.parse(address.trim()).value }.getOrNull()
                if (origin == null) error = R.string.bot_services_invalid_https else open(origin, null)
            })
            val parsedOrigin = runCatching { BotOrigin.parse(address.trim()).value }.getOrNull()
            val alternatives = state.services.filter { it.origin == parsedOrigin && it.id != fixedId }
            if (alternatives.isNotEmpty()) {
                Text(stringResource(R.string.bot_web_existing_profiles))
                alternatives.forEach { service ->
                    BotUiPillButton(service.id.takeLast(8) + " · " + service.name, enabled = !busy, onClick = { open(service.origin, null, service) })
                }
            }
            Text(stringResource(R.string.bot_web_pair_title), style = androidx.compose.material3.MaterialTheme.typography.titleMedium)
            Text(stringResource(R.string.bot_web_pair_help))
            BotUiTextField(stringResource(R.string.bot_pair_link_placeholder), link, { link = it.take(BotOrigin.MAX_URL) }, keyboardType = KeyboardType.Password, visualTransformation = PasswordVisualTransformation())
            BotUiPillButton(stringResource(R.string.bot_pair_link_continue), enabled = !busy && link.isNotBlank(), onClick = {
                accept(runCatching { BotWebPairing.link(link.trim()) }.getOrNull())
            })
            BotUiPillButton(stringResource(R.string.bot_services_scan_qr), enabled = !busy, onClick = {
                runCatching { BotQrScanner.create().scan(this@BotWebEntryActivity, { raw ->
                    if (raw != null) accept(runCatching { BotWebPairing.link(raw) }.getOrNull())
                }, { error = R.string.bot_services_qr_failed }) }.onFailure { error = R.string.bot_services_qr_failed }
            })
            BotUiTextField(stringResource(R.string.bot_native_code), code, { code = it.take(256) }, keyboardType = KeyboardType.Password, visualTransformation = PasswordVisualTransformation())
            BotUiPillButton(stringResource(R.string.bot_web_pair_continue), enabled = !busy && code.isNotBlank(), onClick = {
                accept(runCatching { BotWebPairing.manual(address, code) }.getOrNull())
            })
            error?.let { Text(stringResource(it), color = MikaTheme.colors.bad) }
            TextButton(onClick = { finish() }) { Text(stringResource(R.string.bot_services_cancel)) }
        }
        pending?.let { pairing ->
            AlertDialog(onDismissRequest = { pending = null }, title = { Text(stringResource(R.string.bot_services_pair_confirm)) },
                text = {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(stringResource(R.string.bot_web_pair_confirm, pairing.origin))
                        val choices = if (fixed != null) emptyList() else state.services.filter { it.origin == pairing.origin }
                        if (choices.isNotEmpty()) {
                            Text(stringResource(R.string.bot_web_pair_existing))
                            choices.forEach { service ->
                                TextButton(enabled = !busy, onClick = { pending = null; open(pairing.origin, pairing, service) }) {
                                    Text(service.id.takeLast(8) + " · " + service.name)
                                }
                            }
                        }
                    }
                },
                confirmButton = { TextButton(enabled = !busy, onClick = { pending = null; open(pairing.origin, pairing) }) {
                    Text(stringResource(if (fixed != null) R.string.bot_web_pair_continue else R.string.bot_web_pair_separate))
                } }, dismissButton = { TextButton(onClick = { pending = null }) { Text(stringResource(R.string.bot_services_cancel)) } })
        }
    }
    companion object {
        private const val EXTRA_NATIVE = "web.native"
        private const val EXTRA_SERVICE = "web.service"
        fun intent(context: Context, nativeId: String? = null, serviceId: String? = null) =
            Intent(context, BotWebEntryActivity::class.java).apply {
                if (nativeId != null) putExtra(EXTRA_NATIVE, nativeId)
                if (serviceId != null) putExtra(EXTRA_SERVICE, serviceId)
            }
    }
}
