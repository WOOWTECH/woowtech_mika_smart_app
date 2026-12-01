package com.wangzan101.mika.woowbot

import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

class NativeSessionIdentityTest {
    private val paired = """{"id":"session-fixture","scopes":["client"],"expiresAt":900}"""
    private val saved = BotNativeConnection("connection-fixture", "https://bot.example", "fake-token-fixture", paired, "env-fixture", verified = true, environmentFromPairing = true)
    private val valid = """{"kind":"session","via":"bearer","id":"session-fixture","environmentId":"env-fixture","scopes":["client"],"expiresAt":2000}"""
    private class Server(var code: Int = 200, var body: String = "") : Interceptor {
        var calls = 0
        var hook: () -> Unit = {}
        override fun intercept(chain: Interceptor.Chain): Response {
            calls++
            val request = chain.request()
            assertEquals("https://bot.example/api/auth/session", request.url.toString())
            assertEquals("Bearer fake-token-fixture", request.header("Authorization"))
            assertNull(request.header("Cookie")); assertNull(request.header("Origin"))
            hook()
            return Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(code).message("fixture")
                .body(body.toResponseBody("application/json".toMediaType())).build()
        }
        fun client() = OkHttpClient.Builder().addInterceptor(this).build()
    }
    private fun reason(result: BotNativeSessionIdentity.Result) = (result as BotNativeSessionIdentity.Result.Rejected).reason
    private fun check(server: Server, entry: BotNativeConnection = saved, current: () -> BotNativeConnection? = { entry }, now: Long = 1000) =
        BotNativeSessionIdentity(server.client()).check(entry, current, { now })

    @Test fun authenticatesExactStoredIdentityAndFreshServerExpiry() {
        val server = Server(body = valid)
        val result = check(server) as BotNativeSessionIdentity.Result.Checked
        assertEquals("session-fixture", result.sessionId); assertEquals("env-fixture", result.environmentId)
        assertEquals(setOf("client"), result.scopes); assertEquals(2000, result.expiresAt)
        assertEquals(1, server.calls)
        assertFalse(result.toString().contains("session-fixture"))
    }
    @Test fun missingStoredIdentityCannotBeInventedFromServer() {
        for (entry in listOf(saved.copy(session = "{}"), saved.copy(environmentId = null), saved.copy(environmentFromPairing = false),
            saved.copy(session = paired.replace("session-fixture", "")), saved.copy(retired = true), saved.copy(verified = false),
            saved.copy(session = paired.replace("client", "admin")), saved.copy(origin = "http://bot.example"),
            saved.copy(token = "假token"), saved.copy(token = "bad token"))) {
            val server = Server(body = valid)
            assertEquals(BotNativeSessionIdentity.Failure.LOCAL_UNAVAILABLE, reason(check(server, entry)))
            assertEquals(0, server.calls)
        }
    }
    @Test fun rejectsRemoteMismatchBadExpiryMalformedAndDuplicates() {
        val bad = listOf(valid.replace("session-fixture", "other"), valid.replace("env-fixture", "other"),
            valid.replace("bearer", "cookie"), valid.replace("session\"", "loopback\""),
            valid.replace("\"client\"", "\"admin\""), valid.replace("[\"client\"]", "[\"client\",\"admin\"]"), valid.replace("2000", "1000"),
            valid.replace("2000", "\"2000\""), valid.replace("\"id\":", "\"id\":\"other\",\"\\u0069d\":"),
            valid.replace("[\"client\"]", "[\"client\",\"client\"]"), "{}", "x".repeat(65537))
        for (body in bad) assertEquals(body.take(80), BotNativeSessionIdentity.Failure.INVALID_RESPONSE, reason(check(Server(body = body))))
    }
    @Test fun distinguishes401And403AndNeverFollowsRedirect() {
        assertEquals(BotNativeSessionIdentity.Failure.UNAUTHORIZED, reason(check(Server(401, "ignored"))))
        assertEquals(BotNativeSessionIdentity.Failure.FORBIDDEN, reason(check(Server(403, "ignored"))))
        val redirect = Server(302, valid)
        assertEquals(BotNativeSessionIdentity.Failure.UNAVAILABLE, reason(check(redirect)))
        assertEquals(1, redirect.calls)
    }
    @Test fun rejectsChangedOrRetiredCapturedRecordBeforeAndAfterNetwork() {
        val before = Server(body = valid)
        assertEquals(BotNativeSessionIdentity.Failure.CHANGED, reason(check(before, current = { null })))
        assertEquals(0, before.calls)
        var selected: BotNativeConnection? = saved
        val during = Server(body = valid).apply { hook = { selected = saved.copy(retired = true) } }
        assertEquals(BotNativeSessionIdentity.Failure.CHANGED, reason(check(during, current = { selected })))
        assertEquals(1, during.calls)
        selected = saved
        val late401 = Server(401, "").apply { hook = { selected = saved.copy(token = "new-token") } }
        assertEquals(BotNativeSessionIdentity.Failure.CHANGED, reason(check(late401, current = { selected })))
    }
}
