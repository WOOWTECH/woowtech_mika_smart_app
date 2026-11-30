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
        override fun all() = entries.filterNot { it.retired }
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
        var logoutOnline = true
        var logoutCalls = 0
        val puts = mutableListOf<String>()
        val api = BotNativePushConnections(store, ledger::read, BotNativePushTransport { _, method, path, body, beforeSend ->
            beforeSend()
            if (!online) throw java.io.IOException("synthetic offline")
            if (path == "/api/auth/session") BotPushHttpResponse(200, """{"kind":"session","via":"bearer","id":"$sessionId",
                "environmentId":"$environment","scopes":["client"],"cookieOnly":false,"capabilities":{"woowtechAndroidPush":1},
                "woowtechAndroidPush":{"nativeDevicePath":"${BotNativePushHttpApi.PATH}","nativeAuth":"bearer",
                "nativeContractVersion":1,"payloadVersion":"1","enabled":true,"ready":true}}""")
            else if (method == "PUT") {
                puts.add(Json.parseToJsonElement(body!!).jsonObject["token"]!!.jsonPrimitive.content)
                BotPushHttpResponse(200, """{"v":1,"serviceId":"$service","registrationId":"$registration","state":"registered","registered":true}""")
            } else BotPushHttpResponse(200, """{"v":1,"serviceId":null,"registrationId":null,"state":"absent","registered":false}""")
        }, logout = { logoutCalls++; if (!logoutOnline) throw java.io.IOException("offline") })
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
        assertTrue(runCatching { f.api.prepare() }.isFailure)
        assertEquals("environment-a", f.store.all().single().environmentId)
        assertTrue(f.api.bindings().isEmpty())
        assertEquals(setOf(binding), f.ledger.entries)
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
        assertEquals(2, f.logoutCalls)
    }
    @Test fun sessionMismatchCannotPinEnvironment() = runBlocking {
        val f = Fixture(); f.sessionId = "other-session"
        f.api.prepare()
        assertNull(f.store.all().single().environmentId)
        assertTrue(f.api.bindings().isEmpty())
        assertTrue(f.puts.isEmpty())
    }
    @Test fun confirmedLogoutTransfersOnlyItsOwnPendingLedger() = runBlocking {
        val f = Fixture(); f.api.prepare(); val binding = f.api.bindings().single()
        val peer = BotPushBinding("other-service", "other-identity")
        assertTrue(f.lifecycle.reconcile(firstFcm, setOf(binding)))
        f.ledger.entries += peer
        f.store.entries = f.store.entries.map { it.copy(retired = true) }
        f.online = false // DELETE is ambiguous; logout is independently acknowledged.
        assertTrue(f.api.cleanup(f.lifecycle))
        assertEquals(setOf(peer), f.ledger.entries)
        assertTrue(f.store.entries.isEmpty())
    }
}
