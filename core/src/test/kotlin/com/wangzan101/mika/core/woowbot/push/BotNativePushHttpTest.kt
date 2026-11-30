package com.wangzan101.mika.core.woowbot.push

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class BotNativePushHttpTest {
    private val service = "b91482c6-8dd0-46b3-a2de-13a8c3932762"
    private val registration = "4ed74558-5f97-424a-bfa6-70965405c611"
    private val fcmToken = "synthetic-fcm-device-token-12345"
    private val accessToken = "synthetic-access-token-12345"
    private val credentials get() = BotNativePushCredentials(service, "https://lab.example", accessToken, "session-a", "environment-a")
    private fun session() = """{"kind":"session","via":"bearer","id":"session-a","environmentId":"environment-a",
        "scopes":["client"],"cookieOnly":false,"capabilities":{"woowtechAndroidPush":1},
        "woowtechAndroidPush":{"devicePath":"/api/woowtech/android-push/device","auth":"cookie","acceptsCookieOnly":true,
        "payloadVersion":"1","nativeDevicePath":"/api/woowtech/android-push/native-device","nativeAuth":"bearer",
        "nativeContractVersion":1,"enabled":true,"ready":true}}"""
    private fun registered() = """{"v":1,"serviceId":"$service","registrationId":"$registration","state":"registered","registered":true}"""
    private val absent = """{"v":1,"serviceId":null,"registrationId":null,"state":"absent","registered":false}"""
    private inner class Fixture {
        val c = credentials
        var auth = session()
        var result = BotPushHttpResponse(200, registered())
        var current = true
        var fresh = true
        var beforeDevice: () -> Unit = {}
        var afterDevice: () -> Unit = {}
        val calls = mutableListOf<Triple<String, String, String?>>()
        val api = BotNativePushHttpApi(BotNativePushTransport { _, method, path, body, beforeSend ->
            if (path != "/api/auth/session") beforeDevice()
            beforeSend()
            calls.add(Triple(method, path, body))
            if (path == "/api/auth/session") BotPushHttpResponse(200, auth) else { afterDevice(); result }
        }, { if (it == c.binding) c else null }, { current }, { fresh })
    }
    @Test fun headerIsolationAndFixedRoutes() {
        val transport = BotNativePushOkHttpTransport()
        val discovery = transport.buildRequest(credentials, "GET", "/api/auth/session", null)
        val put = transport.buildRequest(credentials, "PUT", BotNativePushHttpApi.PATH, "{}")
        for (request in listOf(discovery, put)) {
            assertEquals("Bearer $accessToken", request.header("Authorization"))
            for (key in listOf("Cookie", "Origin", "Sec-Fetch-Site")) assertNull(request.header(key))
        }
        assertNull(discovery.header("X-Woowtech-Session-Id"))
        assertEquals("session-a", put.header("X-Woowtech-Session-Id"))
        assertEquals("environment-a", put.header("X-Woowtech-Environment-Id"))
        assertEquals("application", put.body!!.contentType()!!.type)
        assertEquals("json", put.body!!.contentType()!!.subtype)
        for (path in listOf("https://other.example/", "/api/woowtech/android-push/device", "${BotNativePushHttpApi.PATH}?serviceId=other")) {
            try { transport.buildRequest(credentials, "GET", path, null); fail("unexpected route") } catch (_: IllegalArgumentException) { }
        }
    }
    @Test fun nativeDiscoveryDoesNotInferFromCookieCapability() = runBlocking {
        val invalid = listOf(session().replace("\"via\":\"bearer\"", "\"via\":\"cookie\""),
            session().replace("\"nativeAuth\":\"bearer\"", "\"nativeAuth\":\"cookie\""),
            session().replace("\"nativeContractVersion\":1", "\"nativeContractVersion\":2"),
            session().replace("/api/woowtech/android-push/native-device", "/api/woowtech/android-push/device"),
            session().replace("\"session-a\"", "\"session-b\""), session().replace("\"environment-a\"", "\"environment-b\""),
            session().replace("[\"client\"]", "[]"), session().replace("\"cookieOnly\":false", "\"cookieOnly\":true"),
            session().replace("\"woowtechAndroidPush\":1", "\"woowtechAndroidPush\":2"))
        for (auth in invalid) {
            val f = Fixture(); f.auth = auth
            try { f.api.register(f.c.binding, fcmToken); fail("unsupported session") }
            catch (_: BotPushNotReadyException) { } catch (_: BotPushStaleException) { }
            assertTrue(f.calls.all { it.first == "GET" && it.second == "/api/auth/session" })
        }
    }
    @Test fun deployedCookieOnlyCapabilityDoesNotRegisterNativeToken() = runBlocking {
        val f = Fixture()
        f.auth = session().replace(
            ",\"nativeDevicePath\":\"/api/woowtech/android-push/native-device\",\"nativeAuth\":\"bearer\",\n        \"nativeContractVersion\":1", "")
        assertFalse(f.auth.contains("nativeDevicePath"))
        try { f.api.register(f.c.binding, fcmToken); fail("cookie capability must not authorize native registration") }
        catch (_: BotPushNotReadyException) { }
        assertEquals(listOf("GET"), f.calls.map { it.first })
        assertEquals("/api/auth/session", f.calls.single().second)
    }
    @Test fun putUsesOnlyFcmTokenInStrictBody() = runBlocking {
        val f = Fixture(); f.api.register(f.c.binding, fcmToken)
        assertEquals(listOf("GET", "PUT"), f.calls.map { it.first })
        val obj = Json.parseToJsonElement(f.calls.last().third!!).jsonObject
        assertEquals(setOf("v", "platform", "serviceId", "token"), obj.keys)
        assertEquals(JsonPrimitive(fcmToken), obj["token"])
        assertEquals(JsonPrimitive(service), obj["serviceId"])
        assertFalse(f.calls.last().third!!.contains(accessToken))
    }
    @Test fun staleIdentityAndTokenNeverDispatchPut() = runBlocking {
        for (which in 0..1) {
            val f = Fixture(); f.beforeDevice = { if (which == 0) f.current = false else f.fresh = false }
            try { f.api.register(f.c.binding, fcmToken); fail("stale dispatch") } catch (_: BotPushStaleException) { }
            assertEquals(listOf("GET"), f.calls.map { it.first })
        }
    }
    @Test fun cleanupUsesCapturedIdentityAndIgnoresReadyFlag() = runBlocking {
        val f = Fixture(); f.auth = session().replace("\"ready\":true", "\"ready\":false")
        f.current = false; f.fresh = false; f.result = BotPushHttpResponse(200, absent)
        f.api.revoke(f.c.binding)
        assertEquals("${BotNativePushHttpApi.PATH}?serviceId=$service", f.calls.last().second)
        assertNull(f.calls.last().third)
    }
    @Test fun pendingAndInvalidAcknowledgementsAreNotRegistered() = runBlocking {
        val f = Fixture()
        f.result = BotPushHttpResponse(200, registered().replace("\"registered\",\"registered\":true", "\"pending\",\"registered\":false"))
        assertEquals(JsonPrimitive(false), f.api.get(f.c.binding)["registered"])
        try { f.api.register(f.c.binding, fcmToken); fail("pending ack") } catch (_: IllegalStateException) { }
        f.result = BotPushHttpResponse(200, registered().replace(service, "other"))
        try { f.api.register(f.c.binding, fcmToken); fail("wrong alias") } catch (_: IllegalStateException) { }
    }
    @Test fun ambiguousPutAndChangedIdentityKeepLedger() = runBlocking {
        val f = Fixture()
        val ledger = object : BotPushLedger {
            var value = emptySet<BotPushBinding>()
            override fun read() = value
            override fun write(bindings: Set<BotPushBinding>) { value = bindings }
        }
        f.afterDevice = { f.current = false }
        assertFalse(BotPushLifecycle(f.api, ledger).reconcile(fcmToken, setOf(f.c.binding)))
        assertEquals(setOf(f.c.binding), ledger.value)
    }
    @Test fun notReadyPreflightDoesNotLeaveNewLedgerEntry() = runBlocking {
        val f = Fixture(); f.auth = session().replace("\"ready\":true", "\"ready\":false")
        val ledger = object : BotPushLedger {
            var value = emptySet<BotPushBinding>()
            override fun read() = value
            override fun write(bindings: Set<BotPushBinding>) { value = bindings }
        }
        val lifecycle = BotPushLifecycle(f.api, ledger)
        assertFalse(lifecycle.reconcile(fcmToken, setOf(f.c.binding)))
        assertTrue(lifecycle.serverNotReady); assertTrue(ledger.value.isEmpty())
    }
    @Test fun invalidFcmTokenNeverMakesNetworkRequest() = runBlocking {
        val f = Fixture()
        for (token in listOf("short", "x".repeat(4097), "x".repeat(20) + " ", "x".repeat(20) + "\n", accessToken)) {
            try { f.api.register(f.c.binding, token); fail("invalid FCM token") } catch (_: IllegalArgumentException) { }
        }
        assertTrue(f.calls.isEmpty())
    }
    @Test fun relayUnavailableDoesNotErasePossibleRegistration() = runBlocking {
        val f = Fixture(); f.result = BotPushHttpResponse(503, """{"code":"relay_unavailable"}""")
        val ledger = object : BotPushLedger {
            var value = emptySet<BotPushBinding>()
            override fun read() = value
            override fun write(bindings: Set<BotPushBinding>) { value = bindings }
        }
        assertFalse(BotPushLifecycle(f.api, ledger).reconcile(fcmToken, setOf(f.c.binding)))
        assertEquals(setOf(f.c.binding), ledger.value)
    }
}
