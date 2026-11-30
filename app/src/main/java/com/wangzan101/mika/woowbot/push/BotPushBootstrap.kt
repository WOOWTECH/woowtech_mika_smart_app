package com.wangzan101.mika.woowbot.push

import android.Manifest
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.ui.MainActivity
import com.wangzan101.mika.woowbot.BotServices
import com.wangzan101.mika.woowbot.BotNativeStore
import com.wangzan101.mika.core.woowbot.push.BotPushRetirementGate
import kotlinx.coroutines.*

/** Gated common entry. Reflection keeps Firebase bytecode out of upstream/Apporo. */
object BotPushBootstrap {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val retirementGate = BotPushRetirementGate()
    internal fun awaitNativeRetirement() = retirementGate.awaitRetirement()
    @Synchronized fun install(context: Context) {
        if (!BuildConfig.WOOWTECHBOT_ENABLED || BotPushRuntime.controller != null) return
        val app = context.applicationContext
        val tokens = runCatching {
            Class.forName("com.wangzan101.mika.woowbot.push.BotFirebaseTokens")
                .getConstructor(Context::class.java).newInstance(app) as BotPushTokenSource
        }.getOrDefault(DisabledBotPushTokens)
        val registry = BotServices.registry(app)
        val connections = BotPushConnections(registry, BotPushPreferencesLedger(app)::read)
        val native = BotNativePushConnections(NativePushStoreAdapter(BotNativeStore(app)), BotPushPreferencesLedger(app)::read)
        val combined = BotCombinedPushConnections(connections, native, BotPushPreferencesLedger(app)::read)
        val controller = BotPushController(app, tokens, combined.api,
            bindings = combined::bindings, permissionGranted = { permissionGranted(app) },
            serverReady = combined::ready, prepare = combined::prepare, stillCurrent = combined::valid,
            cleanup = native::cleanup, unresolved = combined::unresolvedBindings, discovery = combined.discovery)
        BotServices.onSessionMayHaveChanged = { service -> connections.sessionHint(service); refresh(app) }
        BotServices.beforeSessionCleared = { service -> connections.retiring(service) }
        BotServices.beforeRemoteLogout = { service ->
            val complete = controller.retireBindings { connections.retiredBindings(service) }
            if (complete) connections.forgetRetiring(service)
            complete
        }
        BotPushRuntime.controller = controller
        BotPushRuntime.notifications = BotPushNotifications(app, MainActivity::class.java, controller::accepts,
            acceptsIdentity = controller::acceptsIdentity)
        BotPushRuntime.previews = connections::preview
        BotPushRuntime.verifyNativeTap = native::verifyTap
        refresh(app)
        scope.launch {
            var previous = registry.state.value.services.associate { it.id to it.profileId }
            registry.state.collect { state ->
                val active = state.services.filter { it.enabled }.associate { it.id to it.profileId }
                (previous.keys - active.keys + previous.keys.filter { active[it] != previous[it] }).forEach { id ->
                    BotPushRuntime.notifications?.cancelService(id)
                    BotPushTapEntry.forgetService(id)
                }
                BotPushRuntime.notifications?.cancelStale()
                if (previous != active) {
                    BotPushRuntime.epoch.incrementAndGet()
                    refresh(app)
                }
                previous = active
            }
        }
    }
    fun permissionGranted(context: Context): Boolean =
        (Build.VERSION.SDK_INT < 33 || context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) &&
            context.getSystemService(NotificationManager::class.java).areNotificationsEnabled()

    fun nativeChanged(context: Context, retiredId: String? = null) {
        BotPushRuntime.epoch.incrementAndGet()
        retiredId?.let { id ->
            BotPushRuntime.notifications?.cancelService(id)
            BotPushTapEntry.forgetService(id)
        }
        refresh(context)
    }

    /** Schedule first and block the job until the retired record is durable, even if the Activity is cancelled. */
    suspend fun retireNative(context: Context, id: String): Boolean = withContext(NonCancellable + Dispatchers.IO) {
        val app = context.applicationContext
        val retired = retirementGate.retire(
            schedule = { BotPushRefreshJob.schedule(app) },
            persist = { BotNativeStore(app).retire(id) != null },
            invalidate = {
                BotPushRuntime.epoch.incrementAndGet()
                BotPushRuntime.notifications?.cancelService(id)
                BotPushTapEntry.forgetService(id)
            },
        )
        if (retired) refresh(app)
        retired
    }

    /** Application scope survives Activity destruction so consent/revocation work can finish. */
    fun setOptIn(context: Context, enabled: Boolean) {
        install(context)
        BotPushRuntime.epoch.incrementAndGet()
        scope.launch {
            val complete = runCatching { BotPushRuntime.controller?.setOptIn(enabled) ?: false }.getOrDefault(false)
            if (complete || !enabled) BotPushRuntime.notifications?.cancelStale()
            val drained = runCatching { BotPushPendingInbox.drain(context) }.getOrDefault(false)
            if (!complete || !drained) runCatching { BotPushRefreshJob.schedule(context.applicationContext) }
        }
    }
    fun refresh(context: Context) {
        install(context)
        scope.launch {
            val complete = runCatching { BotPushRuntime.controller?.refresh() ?: false }.getOrDefault(false)
            // An incomplete refresh means some service could not be checked: keep its notifications until it can be.
            if (complete || BotPushRuntime.controller?.optedIn != true) BotPushRuntime.notifications?.cancelStale()
            val drained = runCatching { BotPushPendingInbox.drain(context) }.getOrDefault(false)
            if (!complete || !drained) runCatching { BotPushRefreshJob.schedule(context.applicationContext) }
        }
    }
}
