package com.wangzan101.mika.woowbot.push

import android.app.Activity
import android.content.Context
import android.content.Intent
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.core.woowbot.push.BotNativeTapStatus
import com.wangzan101.mika.core.woowbot.push.BotNativeTapDecision
import com.wangzan101.mika.core.woowbot.push.BotPushRouter
import com.wangzan101.mika.core.woowbot.push.BotPushTarget
import com.wangzan101.mika.woowbot.BotServiceActivity
import com.wangzan101.mika.woowbot.BotServices
import com.wangzan101.mika.woowbot.BotWebTarget
import com.wangzan101.mika.woowbot.BotServicesActivity
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** MainActivity calls only this helper; local conversation notification actions/extras are untouched. */
object BotPushTapEntry {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val drainLock = Mutex()
    private val opening = java.util.concurrent.ConcurrentHashMap.newKeySet<Pair<String, String>>()
    @Volatile private var router: BotPushRouter? = null
    fun releaseNative(deliveryKey: String, identity: String) { opening.remove(deliveryKey to identity) }
    fun finishNative(context: Context, deliveryKey: String, identity: String, accepted: Boolean): Boolean {
        val app = context.applicationContext
        val store = BotPushTapStore(app)
        val target = runCatching { store.all().singleOrNull { it.deliveryKey == deliveryKey && it.authIdentity == identity } }.getOrNull()
            ?: return false
        if (accepted && BotPushServiceIdentity.nativeTapStatus(app, target.serviceId, identity) != BotNativeTapStatus.VERIFIED) return false
        if (runCatching { store.forget(target) }.isFailure) return false
        if (accepted) {
            router?.complete(deliveryKey, identity)
            BotPushPersistentHistory(app, "tapped").remember(deliveryKey)
        } else router?.forget(deliveryKey, identity)
        BotPushRuntime.notifications?.cancelDelivery(deliveryKey, identity)
        releaseNative(deliveryKey, identity)
        return true
    }
    fun forgetService(context: Context, serviceId: String) {
        router?.forgetService(serviceId)
        opening.removeAll { it.first.startsWith("$serviceId|") }
        runCatching { BotPushTapStore(context.applicationContext).forgetService(serviceId) }
    }
    fun handle(activity: Activity, intent: Intent?) {
        if (!BuildConfig.WOOWTECHBOT_ENABLED) return
        val registry = runCatching { BotServices.registry(activity.applicationContext) }.getOrNull() ?: return
        val context = activity.applicationContext
        val store = BotPushTapStore(context)
        val saved = runCatching { store.all() }.getOrDefault(emptyList())
        if (intent?.action != BotPushNotifications.TAP_ACTION && router == null && saved.isEmpty()) return
        val queue = router ?: BotPushRouter({ BotPushServiceIdentity.profile(context, it) != null },
            handled = BotPushPersistentHistory(context, "tapped")).also { router = it }
        saved.forEach { queue.offer(it.data(), it.authIdentity) }
        if (intent?.action == BotPushNotifications.TAP_ACTION && BotPushNotifications.capture(intent, queue)) {
            // Persist native taps before async discovery; the notification also remains visible for an explicit retry.
            queue.snapshot().filter { it.authIdentity != null &&
                BotPushServiceIdentity.profile(context, it.serviceId) == "native:${it.serviceId}" }
                .forEach { runCatching { store.offer(it) } }
        }
        fun reject(target: BotPushTarget) {
            queue.forget(target.deliveryKey, target.authIdentity)
            runCatching { store.forget(target) }
            BotPushRuntime.notifications?.cancelDelivery(target.deliveryKey, target.authIdentity)
        }
        activity.window.decorView.post {
            if (activity.isFinishing || activity.isDestroyed) return@post
            scope.launch {
                drainLock.withLock {
                    val candidates = queue.snapshot().filter { BotPushServiceIdentity.profile(context, it.serviceId) == "native:${it.serviceId}" }
                    if (candidates.isNotEmpty()) withContext(Dispatchers.IO) { BotPushRuntime.controller?.refresh() }
                    val verified = mutableSetOf<Pair<String, String>>()
                    for (target in candidates) {
                        val identity = target.authIdentity
                        val local = BotPushServiceIdentity.nativeTapStatus(context, target.serviceId, identity)
                        when (local) {
                            BotNativeTapStatus.REJECT -> { reject(target); continue }
                            // The last discovery may be offline; a fresh check can distinguish recovery from mismatch.
                            BotNativeTapStatus.RETRY -> Unit
                            BotNativeTapStatus.VERIFIED -> Unit
                        }
                        val captured = identity ?: continue
                        val remote = withContext(Dispatchers.IO) {
                            BotPushRuntime.verifyNativeTap?.invoke(target.serviceId, captured) ?: BotNativeTapStatus.RETRY
                        }
                        when (BotNativeTapDecision.combine(local, remote)) {
                            BotNativeTapStatus.VERIFIED -> {
                                if (runCatching { store.all().any { it.deliveryKey == target.deliveryKey && it.authIdentity == captured } }.getOrDefault(false))
                                    verified.add(target.deliveryKey to captured)
                            }
                            BotNativeTapStatus.REJECT -> reject(target)
                            BotNativeTapStatus.RETRY -> Unit
                        }
                    }
                    if (activity.isFinishing || activity.isDestroyed) return@withLock
                    queue.drain(ready = { id -> BotPushServiceIdentity.profile(context, id) != null }) { target ->
                        val profile = BotPushServiceIdentity.profile(context, target.serviceId)
                        if (profile == "native:${target.serviceId}") {
                            val identity = target.authIdentity
                            when (BotPushServiceIdentity.nativeTapStatus(context, target.serviceId, identity)) {
                                BotNativeTapStatus.REJECT -> { reject(target); return@drain false }
                                BotNativeTapStatus.RETRY -> return@drain false
                                BotNativeTapStatus.VERIFIED -> Unit
                            }
                            if (identity == null || (target.deliveryKey to identity) !in verified) return@drain false
                            val key = target.deliveryKey to identity
                            if (!opening.add(key)) return@drain false
                            val opened = runCatching {
                                // Native and web identities are independent. Do not claim the push's bot/thread
                                // belongs to the web account; let the user choose a web profile and sign in.
                                activity.startActivity(BotServicesActivity.webEntryIntent(activity, nativeId = target.serviceId))
                            }.isSuccess
                            if (opened) {
                                if (!finishNative(context, target.deliveryKey, identity, true)) opening.remove(key)
                            } else opening.remove(key)
                            return@drain false
                        }
                        if (profile == null || !BotServices.supportsIsolation()) return@drain false
                        val service = registry.find(target.serviceId) ?: return@drain false
                        val deep = runCatching { BotWebTarget.url(service, target.botId, target.threadId) }.isSuccess
                        runCatching {
                            activity.startActivity(BotServiceActivity.intent(activity, service.id,
                                target.botId.takeIf { deep }, target.threadId.takeIf { deep }))
                        }.isSuccess
                    }
                }
            }
        }
    }
}
