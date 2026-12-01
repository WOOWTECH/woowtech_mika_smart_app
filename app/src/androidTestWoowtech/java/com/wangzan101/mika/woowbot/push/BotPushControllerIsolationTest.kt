package com.wangzan101.mika.woowbot.push

import android.content.Context
import android.content.ContextWrapper
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.core.woowbot.push.*
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.util.UUID

/** Isolated preferences and fake token source; no Firebase, network or real credentials. */
@RunWith(AndroidJUnit4::class)
class BotPushControllerIsolationTest {
    @Test fun unconfirmedCleanupIsReportedWithoutFirebaseAndClearsAfterRecovery(): Unit = runBlocking {
        val base = InstrumentationRegistry.getInstrumentation().targetContext
        val prefix = "push-cleanup-${UUID.randomUUID()}-"
        val context = object : ContextWrapper(base) {
            override fun getSharedPreferences(name: String, mode: Int) = base.getSharedPreferences(prefix + name, mode)
        }
        var resolved = false
        val controller = BotPushController(context, DisabledBotPushTokens, UnavailableBotPushDeviceApi,
            bindings = { emptySet() }, permissionGranted = { false }, cleanup = { resolved })
        assertFalse(controller.refresh())
        assertTrue(controller.cleanupPending.value)
        resolved = true
        assertTrue(controller.refresh())
        assertFalse(controller.cleanupPending.value)
        context.getSharedPreferences("woowbot_push_ledger", 0).edit().clear().commit()
        context.getSharedPreferences("woowbot_push_consent", 0).edit().clear().commit()
    }
    @Test fun optedInOfflineKeepsTokenAndRecoveryRegistersButOptOutDeletes(): Unit = runBlocking {
        val base = InstrumentationRegistry.getInstrumentation().targetContext
        val prefix = "push-token-${UUID.randomUUID()}-"
        val context = object : ContextWrapper(base) {
            override fun getSharedPreferences(name: String, mode: Int) = base.getSharedPreferences(prefix + name, mode)
        }
        val ledger = BotPushPreferencesLedger(context)
        val native = BotPushBinding("native", "native-session")
        ledger.write(setOf(native))
        var online = false
        var fetched = 0
        var deleted = 0
        var registered = 0
        val tokens = object : BotPushTokenSource {
            override val configured = true
            override suspend fun token(): String { fetched++; return "synthetic-fcm-device-token" }
            override suspend fun disableAndDelete() { deleted++ }
        }
        val api = object : BotPushDeviceApi {
            override suspend fun register(binding: BotPushBinding, token: String) { registered++ }
            override suspend fun revoke(binding: BotPushBinding) = Unit
        }
        val controller = BotPushController(context, tokens, api, bindings = { if (online) setOf(native) else emptySet() },
            permissionGranted = { true }, serverReady = { online }, unresolved = { if (online) emptySet() else setOf(native) })
        assertFalse(controller.setOptIn(true))
        assertEquals(0, deleted); assertEquals(0, fetched); assertEquals(setOf(native), ledger.read())
        online = true
        assertTrue(controller.refresh())
        assertEquals(1, fetched); assertEquals(1, registered); assertEquals(0, deleted)
        online = false
        assertFalse(controller.setOptIn(false))
        assertEquals(1, deleted)
        context.getSharedPreferences("woowbot_push_ledger", 0).edit().clear().commit()
        context.getSharedPreferences("woowbot_push_consent", 0).edit().clear().commit()
    }
    @Test fun unavailableNativeDoesNotBlockCookieOptOutOrTokenDeletion() = runBlocking {
        for (unavailable in listOf(true, false)) {
            val base = InstrumentationRegistry.getInstrumentation().targetContext
            val prefix = "push-isolation-${UUID.randomUUID()}-"
            val context = object : ContextWrapper(base) {
                override fun getSharedPreferences(name: String, mode: Int) = base.getSharedPreferences(prefix + name, mode)
            }
            val ledger = BotPushPreferencesLedger(context)
            val cookie = BotPushBinding("cookie", "cookie-session")
            val native = BotPushBinding("native", "native-session")
            ledger.write(setOf(cookie, native))
            val revoked = mutableListOf<BotPushBinding>()
            var deletedTokens = 0
            val tokens = object : BotPushTokenSource {
                override val configured = true
                override suspend fun token() = error("unexpected token fetch")
                override suspend fun disableAndDelete() { deletedTokens++ }
            }
            val api = object : BotPushDeviceApi {
                override suspend fun register(binding: BotPushBinding, token: String) = error("unexpected registration")
                override suspend fun revoke(binding: BotPushBinding) { revoked.add(binding) }
            }
            val controller = BotPushController(context, tokens, api, bindings = { emptySet() },
                permissionGranted = { true }, serverReady = { true }, unresolved = { if (unavailable) setOf(native) else emptySet() })
            val complete = controller.setOptIn(false)
            assertEquals(1, deletedTokens)
            assertTrue(cookie in revoked)
            if (unavailable) {
                assertFalse(complete)
                assertFalse(native in revoked)
                assertEquals(setOf(native), ledger.read())
            } else {
                assertTrue(complete)
                assertTrue(native in revoked)
                assertTrue(ledger.read().isEmpty())
            }
            context.getSharedPreferences("woowbot_push_ledger", 0).edit().clear().commit()
            context.getSharedPreferences("woowbot_push_consent", 0).edit().clear().commit()
        }
    }
}
