package com.wangzan101.mika.woowbot

import android.Manifest
import android.app.AlertDialog
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.webkit.GeolocationPermissions
import android.webkit.WebView
import androidx.activity.ComponentActivity
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R

/** All methods, callbacks and the Activity Result must run on the main thread. */
internal class BotWebGeolocationAndroid(
    private val activity: ComponentActivity,
    private val current: (WebView, BotService, Int) -> Boolean,
    private val launchCoarsePermission: (Long) -> Unit,
) {
    private fun trace(message: String) {
        if (BuildConfig.DEBUG) android.util.Log.i("BotGeoConsentQA", message)
    }
    private val handler = Handler(Looper.getMainLooper())
    private val grantedViews = java.util.Collections.newSetFromMap(java.util.WeakHashMap<WebView, Boolean>())
    private data class Decision(val profile: String, val generation: Int, val origin: String, val allowed: Boolean)
    private val decisions = java.util.WeakHashMap<WebView, Decision>()
    private var consentOrigin: String? = null
    private var awaitingSystemConfirmation: Long? = null
    private var confirmation: AlertDialog? = null
    private fun hasCoarseOnly() =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED &&
            ContextCompat.checkSelfPermission(activity, Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED
    private val controller = BotWebGeolocationPermissions(object : BotWebGeolocationPermissions.Host {
        override fun nowMillis() = SystemClock.elapsedRealtime()
        // WebView uses the app's existing permission. Do not promise approximate location if
        // another app feature has already obtained precise location for the same package.
        override fun hasCoarseLocation() = hasCoarseOnly()
        override fun requestCoarseLocation(requestId: Long) = launchCoarsePermission(requestId)
        override fun schedule(delayMillis: Long, action: () -> Unit): () -> Unit {
            val task = Runnable(action)
            check(handler.postDelayed(task, delayMillis))
            return { handler.removeCallbacks(task) }
        }
        override fun showConsent(origin: String, answer: (Boolean) -> Unit): () -> Unit {
            consentOrigin = origin
            lateinit var dialog: AlertDialog
            dialog = AlertDialog.Builder(activity)
                .setTitle(R.string.bot_web_location_title)
                .setMessage(activity.getString(R.string.bot_web_location_explain, origin))
                .setPositiveButton(R.string.bot_web_location_allow) { _, _ ->
                    val resumed = activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)
                    val focused = dialog.window?.decorView?.hasWindowFocus() == true
                    trace("siteChoice resumed=$resumed focused=$focused")
                    answer(resumed && focused)
                }
                .setNegativeButton(R.string.bot_web_location_deny) { _, _ -> answer(false) }
                .setOnCancelListener { answer(false) }
                .create()
            dialog.show()
            return { dialog.dismiss() }
        }
    })

    fun request(view: WebView, service: BotService, generation: Int, origin: String, callback: GeolocationPermissions.Callback) {
        fun isCurrent(): Boolean = runCatching {
            !activity.isFinishing && !activity.isDestroyed && activity.lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED) &&
                current(view, service, generation) && service.policy.allows(view.url.orEmpty())
        }.getOrDefault(false)
        val canonical = runCatching { BotOrigin.parse(origin) }.getOrNull()
        val sameOrigin = canonical != null && !canonical.insecureLan && canonical.value == service.origin
        val prior = decisions[view]?.takeIf {
            sameOrigin && isCurrent() && it.profile == service.profileName && it.generation == generation && it.origin == canonical?.value
        }
        if (prior != null) {
            callback.invoke(origin, prior.allowed && hasCoarseOnly(), false)
            return
        }
        controller.request(origin, service.origin, current = ::isCurrent) { allowed ->
            // A timeout or cancellation can settle while the second confirmation is visible.
            awaitingSystemConfirmation?.let { id ->
                awaitingSystemConfirmation = null
                confirmation?.dismiss(); confirmation = null
                controller.systemResult(id, false)
            }
            if (sameOrigin && isCurrent()) decisions[view] = Decision(service.profileName, generation, canonical!!.value, allowed)
            trace("settle allowed=$allowed sameOrigin=$sameOrigin current=${isCurrent()} coarseOnly=${hasCoarseOnly()}")
            if (allowed) grantedViews.add(view)
            // Never persist a site decision in WebView's geolocation permission store.
            callback.invoke(origin, allowed, false)
        }
    }

    fun systemResult(requestId: Long, granted: Boolean) {
        if (awaitingSystemConfirmation != null) return
        trace("systemResult granted=$granted coarseOnly=${hasCoarseOnly()} current=${controller.canConfirmSystemResult(requestId)}")
        if (!granted || !hasCoarseOnly() || !controller.canConfirmSystemResult(requestId)) {
            controller.systemResult(requestId, false)
            return
        }
        awaitingSystemConfirmation = requestId
        hostActive()
    }

    fun hostActive() {
        val id = awaitingSystemConfirmation ?: return
        if (confirmation != null || !activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) ||
            !activity.window.decorView.hasWindowFocus()) return
        if (!controller.canConfirmSystemResult(id) || !hasCoarseOnly()) { finishSystemConfirmation(id, false); return }
        val origin = consentOrigin ?: run { finishSystemConfirmation(id, false); return }
        lateinit var dialog: AlertDialog
        dialog = AlertDialog.Builder(activity)
            .setTitle(R.string.bot_web_location_reconfirm_title)
            .setMessage(activity.getString(R.string.bot_web_location_reconfirm_message, origin))
            .setPositiveButton(R.string.bot_web_location_allow) { _, _ ->
                val resumed = activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)
                val focused = dialog.window?.decorView?.hasWindowFocus() == true
                val coarse = hasCoarseOnly()
                trace("reconfirm resumed=$resumed focused=$focused coarseOnly=$coarse current=${controller.canConfirmSystemResult(id)}")
                finishSystemConfirmation(id, resumed && focused && coarse)
            }
            .setNegativeButton(R.string.bot_web_location_deny) { _, _ -> finishSystemConfirmation(id, false) }
            .setOnCancelListener { finishSystemConfirmation(id, false) }
            .create()
        confirmation = dialog
        dialog.show()
    }

    private fun finishSystemConfirmation(id: Long, allowed: Boolean) {
        if (awaitingSystemConfirmation != id) return
        awaitingSystemConfirmation = null
        confirmation?.dismiss(); confirmation = null
        controller.systemResult(id, allowed)
    }

    fun cancelPending() {
        controller.cancel()
        awaitingSystemConfirmation?.let { finishSystemConfirmation(it, false) }
    }
    fun activityPaused() {
        if (awaitingSystemConfirmation != null) cancelPending() else controller.activityPaused()
    }
    fun hasGrantedLocation(view: WebView): Boolean = view in grantedViews
    fun destroyed(view: WebView) { decisions.remove(view); grantedViews.remove(view) }
}
