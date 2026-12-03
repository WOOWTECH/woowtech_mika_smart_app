package com.wangzan101.mika.woowbot

import android.Manifest
import android.app.AlertDialog
import android.content.pm.PackageManager
import android.webkit.PermissionRequest
import android.webkit.WebView
import androidx.activity.ComponentActivity
import androidx.lifecycle.Lifecycle
import androidx.core.content.ContextCompat
import com.wangzan101.mika.R
import com.wangzan101.mika.BuildConfig

/** Site consent and OS consent are distinct; no permission carries across documents. */
internal class BotWebMediaPermissions(
    private val activity: ComponentActivity,
    private val current: (WebView, BotService, Int) -> Boolean,
    private val launch: (Array<String>) -> Unit,
    private val diagnostics: (WebView, BotService, Int) -> String = { _, _, _ -> "" },
) {
    private data class Pending(
        val view: WebView, val service: BotService, val generation: Int,
        val request: PermissionRequest, val resources: Array<String>, val permissions: Array<String>,
    )

    private var pending: Pending? = null
    private var prompt: AlertDialog? = null
    private val grantedViews = java.util.Collections.newSetFromMap(java.util.WeakHashMap<WebView, Boolean>())
    // A result belongs to the launch that produced it, even if navigation has invalidated the request.
    private var systemPromptInFlight = false
    private var awaitingSystemConfirmation = false

    fun request(view: WebView, service: BotService, generation: Int, request: PermissionRequest) {
        val resources = request.resources
        val permissions = resources.mapNotNull {
            when (it) {
                PermissionRequest.RESOURCE_AUDIO_CAPTURE -> Manifest.permission.RECORD_AUDIO
                PermissionRequest.RESOURCE_VIDEO_CAPTURE -> Manifest.permission.CAMERA
                else -> null
            }
        }
        val origin = request.origin
        if (pending != null || systemPromptInFlight || resources.isEmpty() ||
            permissions.size != resources.size || resources.distinct().size != resources.size ||
            origin.scheme != "https" || !service.policy.allows(origin.toString()) ||
            !current(view, service, generation)) {
            request.deny()
            return
        }
        val item = Pending(view, service, generation, request, resources.copyOf(), permissions.toTypedArray())
        pending = item
        val description = when {
            permissions.size == 2 -> R.string.bot_web_media_both
            permissions.single() == Manifest.permission.CAMERA -> R.string.bot_web_media_camera
            else -> R.string.bot_web_media_microphone
        }
        prompt = AlertDialog.Builder(activity)
            .setTitle(R.string.bot_web_media_title)
            .setMessage(activity.getString(description, service.origin))
            .setPositiveButton(R.string.bot_web_media_allow) { _, _ ->
                prompt = null
                if (pending !== item) return@setPositiveButton
                if (!current(item.view, item.service, item.generation)) { invalidate(item.view); return@setPositiveButton }
                val missing = item.permissions.filter {
                    ContextCompat.checkSelfPermission(activity, it) != PackageManager.PERMISSION_GRANTED
                }
                if (missing.isEmpty()) settle(item, true)
                else {
                    systemPromptInFlight = true
                    runCatching { launch(missing.toTypedArray()) }.onFailure {
                        systemPromptInFlight = false
                        settle(item, false)
                    }
                }
            }
            .setNegativeButton(R.string.bot_web_media_deny) { _, _ -> settle(item, false) }
            .setOnCancelListener { settle(item, false) }
            .create().also { it.show() }
    }

    fun systemResult() {
        if (!systemPromptInFlight) return
        systemPromptInFlight = false
        val item = pending ?: return
        val granted = item.permissions.all {
            ContextCompat.checkSelfPermission(activity, it) == PackageManager.PERMISSION_GRANTED
        }
        if (!granted) { settle(item, false); return }
        // A system result alone does not prove the user stayed on this page while it was pending.
        awaitingSystemConfirmation = true
        hostActive()
    }

    fun hostActive() {
        val item = pending ?: return
        if (!awaitingSystemConfirmation || prompt != null ||
            !activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) ||
            !activity.window.decorView.hasWindowFocus()) return
        if (!current(item.view, item.service, item.generation)) { invalidate(item.view); return }
        val description = when {
            item.permissions.size == 2 -> R.string.bot_web_media_both
            item.permissions.single() == Manifest.permission.CAMERA -> R.string.bot_web_media_camera
            else -> R.string.bot_web_media_microphone
        }
        prompt = AlertDialog.Builder(activity)
            .setTitle(R.string.bot_web_media_reconfirm_title)
            .setMessage(activity.getString(R.string.bot_web_media_reconfirm_message,
                activity.getString(description, item.service.origin)))
            .setPositiveButton(R.string.bot_web_media_allow) { _, _ ->
                val focused = prompt?.window?.decorView?.hasWindowFocus() == true
                val stillGranted = item.permissions.all {
                    ContextCompat.checkSelfPermission(activity, it) == PackageManager.PERMISSION_GRANTED
                }
                if (BuildConfig.DEBUG) {
                    android.util.Log.i("BotMediaConsentQA", "pendingMatch=${pending === item} " +
                        "awaiting=$awaitingSystemConfirmation dialogFocused=$focused osGranted=$stillGranted " +
                        "current=${current(item.view, item.service, item.generation)} " +
                        diagnostics(item.view, item.service, item.generation))
                }
                settle(item, focused && stillGranted)
            }
            .setNegativeButton(R.string.bot_web_media_deny) { _, _ -> settle(item, false) }
            .setOnCancelListener { settle(item, false) }
            .create().also { it.show() }
    }

    fun cancelled(request: PermissionRequest) {
        val item = pending ?: return
        if (item.request !== request) return
        pending = null
        awaitingSystemConfirmation = false
        prompt?.dismiss(); prompt = null
    }

    fun invalidate(view: WebView) {
        val item = pending ?: return
        if (item.view !== view) return
        settle(item, false)
    }

    // The OS permission dialog itself pauses the Activity; do not invalidate that prompt here.
    fun activityPaused(view: WebView) {
        if (!systemPromptInFlight) invalidate(view)
    }

    fun hasPendingPermission(): Boolean = pending != null || systemPromptInFlight

    fun hasGrantedMedia(view: WebView): Boolean = view in grantedViews

    fun destroyed(view: WebView) {
        invalidate(view)
        grantedViews.remove(view)
    }

    private fun settle(item: Pending, grant: Boolean) {
        if (pending !== item) return
        pending = null
        awaitingSystemConfirmation = false
        prompt?.dismiss(); prompt = null
        if (grant && current(item.view, item.service, item.generation)) {
            grantedViews.add(item.view)
            item.request.grant(item.resources)
        } else item.request.deny()
    }
}
