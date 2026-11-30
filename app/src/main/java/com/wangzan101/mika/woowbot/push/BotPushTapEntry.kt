package com.wangzan101.mika.woowbot.push

import android.app.Activity
import android.content.Intent
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.core.woowbot.push.BotPushRouter
import com.wangzan101.mika.woowbot.BotServiceActivity
import com.wangzan101.mika.woowbot.BotServices
import com.wangzan101.mika.woowbot.BotWebTarget
import com.wangzan101.mika.woowbot.BotNativeActivity
import kotlinx.coroutines.*

/** MainActivity calls only this helper; local conversation notification actions/extras are untouched. */
object BotPushTapEntry {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    @Volatile private var router: BotPushRouter? = null
    fun forgetService(serviceId: String) { router?.forgetService(serviceId) }
    fun handle(activity: Activity, intent: Intent?) {
        if (!BuildConfig.WOOWTECHBOT_ENABLED) return
        if (intent?.action != BotPushNotifications.TAP_ACTION && router == null) return
        val registry = runCatching { BotServices.registry(activity.applicationContext) }.getOrNull() ?: return
        val context = activity.applicationContext
        val queue = router ?: BotPushRouter({ BotPushServiceIdentity.profile(context, it) != null },
            handled = BotPushPersistentHistory(context, "tapped")).also { router = it }
        if (intent?.action == BotPushNotifications.TAP_ACTION) BotPushNotifications.capture(intent, queue)
        activity.window.decorView.post {
            if (activity.isFinishing || activity.isDestroyed) return@post
            scope.launch {
                val candidates = queue.snapshot().filter { BotPushServiceIdentity.profile(context, it.serviceId) == "native:${it.serviceId}" }
                if (candidates.isNotEmpty()) {
                    // A cold start has no verified in-memory session until discovery completes.
                    withContext(Dispatchers.IO) { BotPushRuntime.controller?.refresh() }
                }
                val verified = mutableSetOf<Pair<String, String>>()
                for (target in candidates) {
                    val identity = target.authIdentity
                    if (identity == null) { queue.forget(target.deliveryKey, null); continue }
                    if (!BotPushServiceIdentity.nativeTapCurrent(context, target.serviceId, identity)) {
                        queue.forget(target.deliveryKey, identity)
                        continue
                    }
                    val valid = withContext(Dispatchers.IO) {
                        BotPushRuntime.verifyNativeTap?.invoke(target.serviceId, identity) == true
                    }
                    if (valid) verified.add(target.deliveryKey to identity)
                }
                if (activity.isFinishing || activity.isDestroyed) return@launch
                queue.drain(ready = { id -> BotPushServiceIdentity.profile(context, id) != null }) { target ->
                    val profile = BotPushServiceIdentity.profile(context, target.serviceId)
                    if (profile == "native:${target.serviceId}") {
                        val identity = target.authIdentity
                        if (identity == null || (target.deliveryKey to identity) !in verified ||
                            !BotPushServiceIdentity.nativeTapCurrent(context, target.serviceId, identity))
                            return@drain false
                        return@drain runCatching {
                            activity.startActivity(BotNativeActivity.intent(activity, target.serviceId, target.botId, target.threadId, identity))
                        }.isSuccess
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
