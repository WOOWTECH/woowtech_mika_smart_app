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
import com.wangzan101.mika.R

/** All methods, callbacks and the Activity Result must run on the main thread. */
internal class BotWebGeolocationAndroid(
    private val activity: ComponentActivity,
    private val current: (WebView, BotService, Int) -> Boolean,
    private val launchCoarsePermission: (Long) -> Unit,
) {
    private val handler = Handler(Looper.getMainLooper())
    private val grantedViews = java.util.Collections.newSetFromMap(java.util.WeakHashMap<WebView, Boolean>())
    private val controller = BotWebGeolocationPermissions(object : BotWebGeolocationPermissions.Host {
        override fun nowMillis() = SystemClock.elapsedRealtime()
        // WebView uses the app's existing permission. Do not promise approximate location if
        // another app feature has already obtained precise location for the same package.
        override fun hasCoarseLocation() =
            ContextCompat.checkSelfPermission(activity, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED &&
                ContextCompat.checkSelfPermission(activity, Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED
        override fun requestCoarseLocation(requestId: Long) = launchCoarsePermission(requestId)
        override fun schedule(delayMillis: Long, action: () -> Unit): () -> Unit {
            val task = Runnable(action)
            check(handler.postDelayed(task, delayMillis))
            return { handler.removeCallbacks(task) }
        }
        override fun showConsent(origin: String, answer: (Boolean) -> Unit): () -> Unit {
            val dialog = AlertDialog.Builder(activity)
                .setTitle(R.string.bot_web_location_title)
                .setMessage(activity.getString(R.string.bot_web_location_explain, origin))
                .setPositiveButton(R.string.bot_web_location_allow) { _, _ -> answer(true) }
                .setNegativeButton(R.string.bot_web_location_deny) { _, _ -> answer(false) }
                .setOnCancelListener { answer(false) }
                .create()
            dialog.show()
            return { dialog.dismiss() }
        }
    })

    fun request(view: WebView, service: BotService, generation: Int, origin: String, callback: GeolocationPermissions.Callback) {
        controller.request(origin, service.origin, current = {
            !activity.isFinishing && !activity.isDestroyed && activity.lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED) &&
                current(view, service, generation) && service.policy.allows(view.url.orEmpty())
        }) { allowed ->
            if (allowed) grantedViews.add(view)
            // Never persist a site decision in WebView's geolocation permission store.
            callback.invoke(origin, allowed, false)
        }
    }

    fun systemResult(requestId: Long, granted: Boolean) = controller.systemResult(requestId, granted)
    fun cancelPending() = controller.cancel()
    fun activityPaused() = controller.activityPaused()
    fun hasGrantedLocation(view: WebView): Boolean = view in grantedViews
    fun destroyed(view: WebView) { grantedViews.remove(view) }
}
