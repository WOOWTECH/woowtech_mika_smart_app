package com.wangzan101.mika.woowbot

import android.app.Activity
import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class RecoveryAuthenticationTest {
    @Test fun secureScreenLockAndSuccessfulCallbackAreRequired() {
        val activity = Activity()
        val auth = BotNativeRecoveryAuthenticator(activity)
        val results = mutableListOf<Boolean>()
        activity.secure = false
        auth.authenticate("fixture", "fixture") { results.add(it) }
        assertEquals(listOf(false), results)
        activity.failService = true
        auth.authenticate("fixture", "fixture") { results.add(it) }
        assertEquals(listOf(false, false), results)
        activity.failService = false
        activity.secure = true
        auth.authenticate("fixture", "fixture") { results.add(it) }
        assertEquals(BiometricManager.Authenticators.DEVICE_CREDENTIAL, BiometricPrompt.allowed)
        assertEquals(listOf(false, false), results)
        val callback = requireNotNull(BiometricPrompt.latestCallback)
        callback.onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult())
        callback.onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult())
        assertEquals(listOf(false, false, true), results)
    }

    @Test fun cancellationAndDestroyedActivityInvalidateLateSuccess() {
        val activity = Activity()
        val auth = BotNativeRecoveryAuthenticator(activity)
        val results = mutableListOf<Boolean>()
        auth.authenticate("fixture", "fixture") { results.add(it) }
        val first = requireNotNull(BiometricPrompt.latestCallback)
        val signal = requireNotNull(BiometricPrompt.latestSignal)
        auth.cancel()
        assertTrue(signal.isCanceled)
        first.onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult())
        assertTrue(results.isEmpty())
        auth.authenticate("fixture", "fixture") { results.add(it) }
        val second = requireNotNull(BiometricPrompt.latestCallback)
        activity.isDestroyed = true
        second.onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult())
        assertTrue(results.isEmpty())
    }

    @Test fun errorsAndDuplicateChallengesNeverAuthorize() {
        val auth = BotNativeRecoveryAuthenticator(Activity())
        val results = mutableListOf<Boolean>()
        auth.authenticate("fixture", "fixture") { results.add(it) }
        val callback = requireNotNull(BiometricPrompt.latestCallback)
        auth.authenticate("fixture", "fixture") { results.add(it) }
        callback.onAuthenticationError(1, "synthetic")
        callback.onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult())
        assertEquals(listOf(false, false), results)
        try {
            BiometricPrompt.failStart = true
            auth.authenticate("fixture", "fixture") { results.add(it) }
            assertEquals(listOf(false, false, false), results)
        } finally { BiometricPrompt.failStart = false }
    }

    @Test fun unexpectedAuthenticationTypeDoesNotAuthorize() {
        val auth = BotNativeRecoveryAuthenticator(Activity())
        val results = mutableListOf<Boolean>()
        auth.authenticate("fixture", "fixture") { results.add(it) }
        requireNotNull(BiometricPrompt.latestCallback).onAuthenticationSucceeded(
            BiometricPrompt.AuthenticationResult(BiometricPrompt.AUTHENTICATION_RESULT_TYPE_BIOMETRIC))
        assertEquals(listOf(false), results)
    }

    @Test fun rejectedOrCancelledChallengeNeverArchivesTheStore() {
        val dir = Files.createTempDirectory("store-auth-gate-").toFile()
        val store = BotNativeStore(Context(dir))
        store.add("https://fixture.example", BotPairingSession("fixture", "{}"))
        val base = dir.resolve("woowbot-native-connections.enc")
        val stage = dir.resolve("woowbot-native-connections.enc.staging")
        Files.copy(base.toPath(), stage.toPath())
        val reviewed = requireNotNull(store.inspectDuplicateStage())
        val auth = BotNativeRecoveryAuthenticator(Activity())
        fun start() = auth.authenticate("fixture", "fixture") { accepted ->
            if (accepted) store.archiveDuplicateStage(reviewed)
        }
        start()
        val first = requireNotNull(BiometricPrompt.latestCallback)
        first.onAuthenticationError(1, "synthetic")
        assertTrue(stage.exists())
        start()
        val second = requireNotNull(BiometricPrompt.latestCallback)
        auth.cancel()
        second.onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult())
        assertTrue(stage.exists())
        assertTrue(dir.listFiles()!!.none { it.name.startsWith("woowbot-native-archive-") })
        start()
        requireNotNull(BiometricPrompt.latestCallback).onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult())
        assertFalse(stage.exists())
        assertEquals(1, dir.listFiles()!!.count { it.name.startsWith("woowbot-native-archive-") })
        assertEquals(1, store.visible().size)
    }
}
