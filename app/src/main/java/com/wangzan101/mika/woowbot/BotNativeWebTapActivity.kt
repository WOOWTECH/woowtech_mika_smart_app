package com.wangzan101.mika.woowbot

import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import com.wangzan101.mika.core.woowbot.push.BotPushTarget
import com.wangzan101.mika.i18n.AppLanguage
import com.wangzan101.mika.ui.BotUiPillButton
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.theme.appearanceDark
import com.wangzan101.mika.woowbot.push.BotPushServiceIdentity
import com.wangzan101.mika.woowbot.push.BotPushTapEntry

/** A notification is not evidence that any web profile is the same account. */
class BotNativeWebTapActivity : ComponentActivity() {
    private var target: BotPushTarget? = null
    override fun attachBaseContext(newBase: Context) = super.attachBaseContext(AppLanguage.wrap(newBase))
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!BuildConfig.WOOWTECHBOT_ENABLED) { finish(); return }
        target = BotNativeWebTapHandoff.take(intent.getStringExtra(TICKET))
        intent.removeExtra(TICKET)
        val captured = target ?: run { finish(); return }
        setContent {
            MikaTheme(dark = appearanceDark()) { Entry(captured) }
        }
    }

    override fun onDestroy() {
        target?.let { value -> value.authIdentity?.let { BotPushTapEntry.releaseNative(value.deliveryKey, it) } }
        target = null
        super.onDestroy()
    }

    @Composable
    private fun Entry(captured: BotPushTarget) {
        val registry = remember { runCatching { BotServices.registry(this) }.getOrNull() }
        val native = remember { runCatching {
            BotNativeStore(this).visible().singleOrNull { it.id == captured.serviceId }?.let { it.id to it.origin }
        }.getOrNull() }
        var setup by remember { mutableStateOf(false) }
        var error by remember { mutableStateOf(false) }
        Column(Modifier.fillMaxSize().safeDrawingPadding().verticalScroll(rememberScrollState()).padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Text(stringResource(R.string.bot_web_tap_title), color = MikaTheme.colors.ink)
            Text(stringResource(R.string.bot_web_tap_explain), color = MikaTheme.colors.ink2)
            if (registry == null || native == null || !BotServices.supportsIsolation()) {
                Text(stringResource(R.string.bot_web_tap_unavailable), color = MikaTheme.colors.bad)
            } else {
                Text(native.second, color = MikaTheme.colors.ink2)
                val state by registry.state.collectAsState()
                BotNativeWebTapChoices.forOrigin(native.second, state.services).forEach { service ->
                    BotUiPillButton(service.name + " · " + service.origin, onClick = {
                        runCatching {
                            check(BotPushServiceIdentity.nativeTapCurrent(this@BotNativeWebTapActivity, captured.serviceId, captured.authIdentity))
                            val current = registry.find(service.id)
                            check(current != null && current.profileId == service.profileId && current.origin == native.second)
                            if (!current.enabled) registry.setEnabled(current.id, true)
                            // A root URL only. The website authenticates and the user verifies the account.
                            startActivity(BotServiceActivity.intent(this@BotNativeWebTapActivity, current.id))
                            finish()
                        }.onFailure { error = true }
                    })
                }
                if (state.services.none { it.nativeConnectionId == native.first })
                    BotUiPillButton(stringResource(R.string.bot_web_tap_new),
                        enabled = state.services.size < BotServiceRegistry.MAX_SERVICES, onClick = { setup = true })
                if (setup) WebSetupDialog(registry, native.first to native.second,
                    onScan = { result -> runCatching { BotQrScanner.create().scan(this@BotNativeWebTapActivity, result) { result(null) } }.onFailure { result(null) } },
                    onDone = { setup = false }, onOpen = { id ->
                        check(BotPushServiceIdentity.nativeTapCurrent(this@BotNativeWebTapActivity, captured.serviceId, captured.authIdentity))
                        startActivity(BotServiceActivity.intent(this@BotNativeWebTapActivity, id)); finish()
                    }, onPair = { id, url ->
                        check(BotPushServiceIdentity.nativeTapCurrent(this@BotNativeWebTapActivity, captured.serviceId, captured.authIdentity))
                        BotServiceActivity.openPairing(this@BotNativeWebTapActivity, id, url); finish()
                    })
            }
            if (error) Text(stringResource(R.string.bot_web_tap_unavailable), color = MikaTheme.colors.bad)
            BotUiPillButton(stringResource(R.string.bot_services_cancel), onClick = { finish() })
        }
    }

    companion object {
        private const val TICKET = "woowbot.nativeWebTicket"
        internal fun intent(context: Context, ticket: String) =
            Intent(context, BotNativeWebTapActivity::class.java).putExtra(TICKET, ticket)
    }

}
