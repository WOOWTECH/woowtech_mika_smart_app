package android.hardware.biometrics

import android.app.Activity
import android.os.CancellationSignal
import java.util.concurrent.Executor

object BiometricManager { object Authenticators { const val DEVICE_CREDENTIAL = 32768 } }
class BiometricPrompt {
    class AuthenticationResult(val authenticationType: Int = AUTHENTICATION_RESULT_TYPE_DEVICE_CREDENTIAL)
    open class AuthenticationCallback {
        open fun onAuthenticationSucceeded(result: AuthenticationResult) {}
        open fun onAuthenticationError(errorCode: Int, errString: CharSequence) {}
    }
    class Builder(@Suppress("UNUSED_PARAMETER") activity: Activity) {
        fun setTitle(@Suppress("UNUSED_PARAMETER") title: CharSequence) = this
        fun setDescription(@Suppress("UNUSED_PARAMETER") description: CharSequence) = this
        fun setAllowedAuthenticators(value: Int) = apply { allowed = value }
        fun build() = BiometricPrompt()
    }
    fun authenticate(signal: CancellationSignal, executor: Executor, callback: AuthenticationCallback) {
        if (failStart) throw IllegalStateException("synthetic prompt failure")
        latestSignal = signal
        latestCallback = callback
        @Suppress("UNUSED_VARIABLE") val ignored = executor
    }
    companion object {
        const val AUTHENTICATION_RESULT_TYPE_DEVICE_CREDENTIAL = 1
        const val AUTHENTICATION_RESULT_TYPE_BIOMETRIC = 2
        var allowed = 0
        var failStart = false
        var latestSignal: CancellationSignal? = null
        var latestCallback: AuthenticationCallback? = null
    }
}
