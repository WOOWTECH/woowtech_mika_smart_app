package com.wangzan101.mika.woowbot

import android.app.Activity
import android.app.KeyguardManager
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.CancellationSignal

/** One foreground challenge. Cancellation and activity destruction invalidate its callback. */
internal class BotNativeRecoveryAuthenticator(private val activity: Activity) {
    private var pending: CancellationSignal? = null

    fun authenticate(title: String, description: String, result: (Boolean) -> Unit) {
        val secure = runCatching { activity.getSystemService(KeyguardManager::class.java)?.isDeviceSecure == true }.getOrDefault(false)
        if (pending != null || activity.isFinishing || activity.isDestroyed || !secure) {
            result(false)
            return
        }
        val signal = CancellationSignal()
        pending = signal
        fun finish(accepted: Boolean) {
            if (pending !== signal) return
            pending = null
            if (!activity.isFinishing && !activity.isDestroyed && !signal.isCanceled) result(accepted)
        }
        try {
            BiometricPrompt.Builder(activity).setTitle(title).setDescription(description)
                .setAllowedAuthenticators(BiometricManager.Authenticators.DEVICE_CREDENTIAL).build()
                .authenticate(signal, activity.mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) =
                        finish(result.authenticationType == BiometricPrompt.AUTHENTICATION_RESULT_TYPE_DEVICE_CREDENTIAL)
                    override fun onAuthenticationError(errorCode: Int, errString: CharSequence) = finish(false)
                })
        } catch (_: Exception) { finish(false) }
    }

    fun cancel() {
        val signal = pending
        pending = null
        signal?.cancel()
    }
}
