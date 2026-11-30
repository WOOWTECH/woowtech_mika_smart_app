package com.wangzan101.mika.woowbot.push

import com.wangzan101.mika.core.woowbot.push.*
import com.wangzan101.mika.woowbot.BotNativeConnection
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.*
import org.junit.Test

class BotNativePushConnectionsTest {
    private val service = "11111111-1111-4111-8111-111111111111"
    private val registration = "22222222-2222-4222-8222-222222222222"
    private val access = "synthetic-access-token-123456"
    private val firstFcm = "synthetic-fcm-first-token-12345"
    private val secondFcm = "synthetic-fcm-next-token-123456"
    private val entry get() = BotNativeConnection(service, "https://native.example", access, """{"id":"paired-session"}""")
    private class Store(var entries: List<BotNativeConnection>) : NativePushStore {
        var failRead = false
        override fun all(): List<BotNativeConnection> {
            if (failRead) throw java.io.IOException("synthetic storage failure")
            return entries.filterNot { it.retired }
        }
        override fun retired() = entries.filter { it.retired }
        override fun pinEnvironment(captured: BotNativeConnection, environment: String): BotNativeConnection? {
            val found = entries.firstOrNull { it == captured && !it.retired } ?: return null
            if (found.environmentId != null && found.environmentId != environment) return null
            val updated = found.copy(environmentId = environment)
            entries = entries.map { if (it == found) updated else it }
            return updated
        }
        override fun forgetRetired(id: String) { entries = entries.filterNot { it.id == id && it.retired } }
    }
    private class Ledger : BotPushLedger {
        var entries = emptySet<BotPushBinding>()
        override fun read() = entries
        override fun write(bindings: Set<BotPushBinding>) { entries = bindings }
    }
    private inner class Fixture {
        val store = Store(listOf(entry))
        val ledger = Ledger()
        var environment = "environment-a"
        var sessionId = "paired-session"
        var online = true
        var deleteFails = false
        var nativeCapabilityAvailable = true
        var logoutOnline = true
        var loseLogoutResponse = false
        var logoutCalls = 0
        var loggedOut = false
        val cleanupCalls = mutableListOf<String>()
        val puts = mutableListOf<String>()
        val api = BotNativePushConnections(store, ledger::read, BotNativePushTransport { _, method, path, body, beforeSend ->
            beforeSend()
            if (!online) throw java.io.IOException("synthetic offline")
            if (loggedOut) return@BotNativePushTransport BotPushHttpResponse(401, "{}")
            if (path == "/api/auth/session") BotPushHttpResponse(200, """{"kind":"session","via":"bearer","id":"$sessionId",
                "environmentId":"$environment","scopes":["client"],"cookieOnly":false,"capabilities":{"woowtechAndroidPush":1},
                "woowtechAndroidPush":{"nativeDevicePath":"${BotNativePushHttpApi.PATH}","nativeAuth":"bearer",
                "nativeContractVersion":1,"payloadVersion":"1","enabled":true,"ready":true}}""".let {
                    if (nativeCapabilityAvailable) it else it.replace("\"nativeContractVersion\":1,", "")
                })
            else if (method == "PUT") {
                puts.add(Json.parseToJsonElement(body!!).jsonObject["token"]!!.jsonPrimitive.content)
                BotPushHttpResponse(200, """{"v":1,"serviceId":"$service","registrationId":"$registration","state":"registered","registered":true}""")
            } else {
                cleanupCalls.add("DELETE")
                if (deleteFails) BotPushHttpResponse(503, """{"code":"relay_unavailable"}""")
                else BotPushHttpResponse(200, """{"v":1,"serviceId":null,"registrationId":null,"state":"absent","registered":false}""")
            }
        }, logout = {
            cleanupCalls.add("logout")
            logoutCalls++
            if (loggedOut) throw java.io.IOException("synthetic 401")
            if (!logoutOnline) throw java.io.IOException("offline")
            loggedOut = true // The server invalidates the Bearer token on success.
            if (loseLogoutResponse) throw java.io.IOException("synthetic lost response")
        })
        val lifecycle = BotPushLifecycle(api.api, ledger)
    }
    @Test fun pairingPinsEnvironmentAndRotationKeepsOneIdentity() = runBlocking {
        val f = Fixture(); f.api.prepare()
        assertEquals("environment-a", f.store.all().single().environmentId)
        val binding = f.api.bindings().single()
        assertTrue(f.lifecycle.reconcile(firstFcm, setOf(binding)))
        assertTrue(f.lifecycle.reconcile(secondFcm, setOf(binding)))
        assertEquals(listOf(firstFcm, secondFcm), f.puts)
        assertEquals(setOf(binding), f.ledger.entries)
    }
    @Test fun changedServerEnvironmentNeverRebindsOrRegisters() = runBlocking {
        val f = Fixture(); f.api.prepare(); val binding = f.api.bindings().single()
        assertTrue(f.lifecycle.reconcile(firstFcm, setOf(binding)))
        f.environment = "environment-b"
        f.api.prepare()
        assertEquals("environment-a", f.store.all().single().environmentId)
        assertTrue(f.api.bindings().isEmpty())
        assertEquals(setOf(binding), f.ledger.entries)
        assertEquals(setOf(binding), f.api.unresolvedBindings())
        assertEquals(listOf(firstFcm), f.puts)
    }
    @Test fun retirementHidesConnectionAndRetriesOfflineLogoutAfterRestart() = runBlocking {
        val f = Fixture(); f.api.prepare(); val binding = f.api.bindings().single()
        assertTrue(f.lifecycle.reconcile(firstFcm, setOf(binding)))
        f.store.entries = f.store.entries.map { it.copy(retired = true) }
        f.online = false; f.logoutOnline = false
        assertFalse(f.api.cleanup(f.lifecycle))
        assertTrue(f.store.all().isEmpty())
        assertEquals(1, f.store.retired().size)
        assertEquals(setOf(binding), f.ledger.entries)
        f.online = true; f.logoutOnline = true
        assertTrue(f.api.cleanup(f.lifecycle))
        assertTrue(f.store.entries.isEmpty())
        assertTrue(f.ledger.entries.isEmpty())
        assertEquals(1, f.logoutCalls)
    }
    @Test fun sessionMismatchCannotPinEnvironment() = runBlocking {
        val f = Fixture(); f.sessionId = "other-session"
        f.api.prepare()
        assertNull(f.store.all().single().environmentId)
        assertTrue(f.api.bindings().isEmpty())
        assertTrue(f.puts.isEmpty())
    }
    @Test fun failedDeleteRetainsBearerUntilRetryThenLogsOut() = runBlocking {
        val f = Fixture(); f.api.prepare(); val binding = f.api.bindings().single()
        val peer = BotPushBinding("other-service", "other-identity")
        assertTrue(f.lifecycle.reconcile(firstFcm, setOf(binding)))
        f.ledger.entries += peer
        f.store.entries = f.store.entries.map { it.copy(retired = true) }
        f.deleteFails = true
        assertFalse(f.api.cleanup(f.lifecycle))
        assertEquals(listOf("DELETE"), f.cleanupCalls)
        assertEquals(0, f.logoutCalls)
        assertFalse(f.loggedOut)
        assertEquals(setOf(peer, binding), f.ledger.entries)
        assertEquals(1, f.store.retired().size)
        f.deleteFails = false
        assertTrue(f.api.cleanup(f.lifecycle))
        assertEquals(listOf("DELETE", "DELETE", "logout"), f.cleanupCalls)
        assertTrue(f.loggedOut)
        assertEquals(setOf(peer), f.ledger.entries)
        assertTrue(f.store.retired().isEmpty())
    }
    @Test fun successfulDeleteIsNotRepeatedWhileLogoutRetries() = runBlocking {
        val f = Fixture(); f.api.prepare(); val binding = f.api.bindings().single()
        assertTrue(f.lifecycle.reconcile(firstFcm, setOf(binding)))
        f.store.entries = f.store.entries.map { it.copy(retired = true) }
        f.logoutOnline = false
        assertFalse(f.api.cleanup(f.lifecycle))
        assertEquals(listOf("DELETE", "logout"), f.cleanupCalls)
        assertTrue(f.ledger.entries.isEmpty())
        assertEquals(1, f.store.retired().size)
        f.logoutOnline = true
        assertTrue(f.api.cleanup(f.lifecycle))
        assertEquals(listOf("DELETE", "logout", "logout"), f.cleanupCalls)
        assertTrue(f.loggedOut)
        assertTrue(f.store.retired().isEmpty())
    }
    @Test fun missingNativeCapabilityRetainsCleanupUntilCapabilityReturns() = runBlocking {
        val f = Fixture(); f.api.prepare(); val binding = f.api.bindings().single()
        assertTrue(f.lifecycle.reconcile(firstFcm, setOf(binding)))
        f.store.entries = f.store.entries.map { it.copy(retired = true) }
        f.nativeCapabilityAvailable = false
        repeat(2) { assertFalse(f.api.cleanup(f.lifecycle)) }
        assertTrue(f.cleanupCalls.isEmpty())
        assertFalse(f.loggedOut)
        assertEquals(setOf(binding), f.ledger.entries)
        assertEquals(1, f.store.retired().size)
        f.nativeCapabilityAvailable = true
        assertTrue(f.api.cleanup(f.lifecycle))
        assertEquals(listOf("DELETE", "logout"), f.cleanupCalls)
        assertTrue(f.ledger.entries.isEmpty())
        assertTrue(f.store.retired().isEmpty())
    }
    @Test fun lostLogoutResponseAndLater401RetainUnconfirmedRetirement() = runBlocking {
        val f = Fixture(); f.api.prepare(); val binding = f.api.bindings().single()
        assertTrue(f.lifecycle.reconcile(firstFcm, setOf(binding)))
        f.store.entries = f.store.entries.map { it.copy(retired = true) }
        f.loseLogoutResponse = true
        assertFalse(f.api.cleanup(f.lifecycle))
        assertTrue(f.loggedOut)
        assertTrue(f.ledger.entries.isEmpty()) // Only the acknowledged DELETE clears this.
        assertEquals(1, f.store.retired().size)
        repeat(2) { assertFalse(f.api.cleanup(f.lifecycle)) }
        assertEquals(listOf("DELETE", "logout", "logout", "logout"), f.cleanupCalls)
        assertEquals(1, f.store.retired().size)
    }
    @Test fun unknownRecordedIdentityNeverLogsOutOrDropsItsLedger() = runBlocking {
        val f = Fixture(); f.api.prepare()
        val unknown = BotPushBinding(service, "unexpected-identity")
        f.ledger.entries = setOf(unknown)
        f.store.entries = f.store.entries.map { it.copy(retired = true) }
        assertFalse(f.api.cleanup(f.lifecycle))
        assertTrue(f.cleanupCalls.isEmpty())
        assertEquals(setOf(unknown), f.ledger.entries)
        assertEquals(1, f.store.retired().size)
    }
    @Test fun tapRequiresLiveOriginalSessionEnvironmentAndLedger() = runBlocking {
        val f = Fixture(); f.api.prepare(); val binding = f.api.bindings().single()
        assertTrue(f.lifecycle.reconcile(firstFcm, setOf(binding)))
        assertEquals(BotNativeTapStatus.VERIFIED, f.api.verifyTap(service, binding.authIdentity))
        f.online = false
        f.api.prepare()
        assertEquals(BotNativeTapStatus.RETRY, f.api.verifyTap(service, binding.authIdentity))
        f.online = true; f.api.prepare()
        assertEquals(BotNativeTapStatus.VERIFIED, f.api.verifyTap(service, binding.authIdentity))
        f.environment = "environment-b"
        assertEquals(BotNativeTapStatus.REJECT, f.api.verifyTap(service, binding.authIdentity))
        f.environment = "environment-a"; f.sessionId = "different-session"
        assertEquals(BotNativeTapStatus.REJECT, f.api.verifyTap(service, binding.authIdentity))
        f.sessionId = "paired-session"
        f.ledger.entries = setOf(BotPushBinding(service, "0".repeat(64)))
        assertEquals(BotNativeTapStatus.REJECT, f.api.verifyTap(service, binding.authIdentity))
        f.ledger.entries = setOf(binding)
        assertEquals(BotNativeTapStatus.VERIFIED, f.api.verifyTap(service, binding.authIdentity))
    }
    @Test fun offlineNativePreservesItsLedgerButDoesNotStopOtherRevocation() = runBlocking {
        val f = Fixture(); f.api.prepare(); val nativeBinding = f.api.bindings().single()
        assertTrue(f.lifecycle.reconcile(firstFcm, setOf(nativeBinding)))
        val cookie = BotPushBinding("cookie-service", "cookie-identity")
        f.ledger.entries += cookie
        f.online = false
        f.api.prepare()
        val revoked = mutableListOf<BotPushBinding>()
        val combined = BotPushLifecycle(object : BotPushDeviceApi {
            override suspend fun register(binding: BotPushBinding, token: String) { fail("unexpected registration") }
            override suspend fun revoke(binding: BotPushBinding) { revoked.add(binding) }
        }, f.ledger)
        assertFalse(combined.reconcile(null, emptySet(), f.api.unresolvedBindings()))
        assertEquals(listOf(cookie), revoked)
        assertEquals(setOf(nativeBinding), f.ledger.entries)
        f.online = true; f.api.prepare()
        assertTrue(f.api.unresolvedBindings().isEmpty())
        assertTrue(combined.reconcile(null, emptySet(), f.api.unresolvedBindings()))
        assertTrue(f.ledger.entries.isEmpty())
    }
    @Test fun combinedDiscoveryIsolatesUnavailableNativeAndStorageFailure() = runBlocking {
        for (storageFailure in listOf(false, true)) {
            val f = Fixture(); f.api.prepare(); val native = f.api.bindings().single()
            assertTrue(f.lifecycle.reconcile(firstFcm, setOf(native)))
            val cookie = BotPushBinding("cookie-service", "cookie-identity")
            f.ledger.entries += cookie
            val revoked = mutableListOf<BotPushBinding>()
            val cookies = object : CookiePushConnections {
                override val discovery = kotlinx.coroutines.flow.MutableStateFlow<Map<String, BotPushDiscovery>>(emptyMap())
                override val api = object : BotPushDeviceApi {
                    override suspend fun register(binding: BotPushBinding, token: String) = Unit
                    override suspend fun revoke(binding: BotPushBinding) { revoked.add(binding) }
                }
                override fun bindings() = setOf(cookie)
                override fun hasSession(binding: BotPushBinding) = binding == cookie
                override fun valid() = true
                override suspend fun prepare() = Unit
            }
            val combined = BotCombinedPushConnections(cookies, f.api, f.ledger::read)
            if (storageFailure) f.store.failRead = true else f.online = false
            combined.prepare()
            assertTrue(combined.valid())
            assertEquals(setOf(native), combined.unresolvedBindings())
            assertFalse(BotPushLifecycle(combined.api, f.ledger).reconcile(null, emptySet(), combined.unresolvedBindings()))
            assertEquals(listOf(cookie), revoked)
            assertEquals(setOf(native), f.ledger.entries)
            f.store.failRead = false; f.online = true
            combined.prepare()
            assertTrue(combined.unresolvedBindings().isEmpty())
        }
    }
}
