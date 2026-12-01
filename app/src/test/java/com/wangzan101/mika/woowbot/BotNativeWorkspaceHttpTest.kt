package com.wangzan101.mika.woowbot

import java.util.concurrent.atomic.AtomicInteger
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

class BotNativeWorkspaceHttpTest {
    private val policy = BotNativeWorkspaceRoutes.POLICY
    private val token = "synthetic-test-token"
    private fun client(interceptor: Interceptor) = OkHttpClient.Builder().addInterceptor(interceptor).build()
    private fun reply(chain: Interceptor.Chain, code: Int, content: String, type: String = "application/json") =
        Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(code).message("test")
            .header("Content-Type", type).header("Set-Cookie", "private=value").header("X-Secret", "hidden")
            .body(content.toResponseBody(type.toMediaType())).build()
    private fun failure(block: () -> Unit): String {
        try { block(); fail("expected failure") } catch (e: BotNativeWorkspaceHttp.Failure) { return e.code }
        error("unreachable")
    }

    @Test fun jsonCallsUseNativeBearerAndExposeOnlyFilteredHeaders() {
        val http = BotNativeWorkspaceHttp("https://bot.example", token, client { chain ->
            assertEquals("Bearer $token", chain.request().header("Authorization"))
            assertNull(chain.request().header("Cookie"))
            assertEquals("/api/bots?messages=50", chain.request().url.encodedPath + "?" + chain.request().url.encodedQuery)
            reply(chain, 200, "{\"bots\":[]}")
        })
        val result = http.prepare(policy, "GET", "/api/bots?messages=50", mapOf("Accept" to "application/json"), null).execute()
        assertEquals(200, result.status)
        assertEquals("{\"bots\":[]}", result.body.toString(Charsets.UTF_8))
        assertFalse(result.headers.containsKey("set-cookie"))
        assertFalse(result.headers.containsKey("x-secret"))
        assertEquals("application/json", result.headers["content-type"])
        assertFalse(result.toString().contains(token))
    }

    @Test fun refusesRedirectResponseForMutation() {
        val calls = AtomicInteger()
        val http = BotNativeWorkspaceHttp("https://bot.example", token, client { chain ->
            calls.incrementAndGet()
            reply(chain, 302, "{}").newBuilder().header("Location", "https://other.example/").build()
        })
        val pending = http.prepare(policy, "POST", "/api/bots/b/messages", mapOf("Content-Type" to "application/json"), "{}".toByteArray())
        assertEquals("REDIRECT_REFUSED", failure { pending.execute() })
        assertEquals(1, calls.get())
    }

    @Test fun rejectsUntrustedHeadersSessionProjectionAndBadBodies() {
        val http = BotNativeWorkspaceHttp("https://bot.example", token, client { error("network must not be reached") })
        assertEquals("INVALID_REQUEST", failure { http.prepare(policy, "GET", "/api/bots", mapOf("Authorization" to "forged"), null) })
        assertEquals("INVALID_REQUEST", failure { http.prepare(policy, "GET", "/api/bots", mapOf("Cookie" to "forged"), null) })
        assertEquals("INVALID_REQUEST", failure { http.prepare(policy, "GET", "/api/bots", mapOf("Accept" to "ok", "accept" to "ok"), null) })
        assertEquals("UNSUPPORTED_OPERATION", failure { http.prepare(policy, "GET", "/api/auth/session", emptyMap(), null) })
        assertEquals("FORBIDDEN_ROUTE", failure { http.prepare(null, "GET", "/api/bots", emptyMap(), null) })
        assertEquals("FORBIDDEN_ROUTE", failure { http.prepare(policy, "GET", "https://other.example/api/bots", emptyMap(), null) })
        assertEquals("INVALID_REQUEST", failure { http.prepare(policy, "POST", "/api/bots/b/read", mapOf("content-type" to "application/json"), null) })
        assertEquals("INVALID_REQUEST", failure { http.prepare(policy, "POST", "/api/bots/b/messages", mapOf("content-type" to "application/json"), "not json".toByteArray()) })
        assertEquals("TOO_LARGE", failure { http.prepare(policy, "POST", "/api/bots/b/messages", mapOf("content-type" to "application/json"), ByteArray(1024 * 1024 + 1)) })
    }

    @Test fun permissionDenialIsReturnedAndNotTreatedAsLogout() {
        val http = BotNativeWorkspaceHttp("https://bot.example", token, client { chain -> reply(chain, 403, "{\"error\":\"forbidden\"}") })
        assertEquals(403, http.prepare(policy, "GET", "/api/bots", emptyMap(), null).execute().status)
        assertEquals(403, http.prepare(policy, "GET", "/api/bots", emptyMap(), null).execute().status)
    }

    @Test fun appliesMimeWhitespaceAndHeaderValueLimitsAtTheTransportBoundary() {
        val http = BotNativeWorkspaceHttp("https://bot.example", token, client { chain ->
            assertEquals("application/json;\tcharset=utf-8", chain.request().header("Content-Type"))
            reply(chain, 200, "{}")
        })
        val path = "/api/bots/b/read"
        assertEquals(200, http.prepare(policy, "POST", path,
            mapOf("content-type" to "application/json;\tcharset=utf-8", "accept" to "a".repeat(2048)), "{}".toByteArray()).execute().status)
        assertEquals("TOO_LARGE", failure { http.prepare(policy, "GET", "/api/bots", mapOf("accept" to "a".repeat(2049)), null) })
        http.prepare(policy, "GET", "/api/bots", mapOf("accept" to "a".repeat(2048), "if-match" to "b".repeat(2034)), null)
        assertEquals("TOO_LARGE", failure { http.prepare(policy, "GET", "/api/bots",
            mapOf("accept" to "a".repeat(2048), "if-match" to "b".repeat(2035)), null) })
        assertEquals("INVALID_REQUEST", failure { http.prepare(policy, "GET", "/api/bots", mapOf("accept" to "a\r\nb"), null) })
    }

    @Test fun limitsResponseAndRejectsNonJson() {
        val large = BotNativeWorkspaceHttp("https://bot.example", token, client { chain -> reply(chain, 200, "\"" + "x".repeat(2 * 1024 * 1024) + "\"") })
        assertEquals("TOO_LARGE", failure { large.prepare(policy, "GET", "/api/bots", emptyMap(), null).execute() })
        val html = BotNativeWorkspaceHttp("https://bot.example", token, client { chain -> reply(chain, 200, "<html>", "text/html") })
        assertEquals("UNSUPPORTED_MEDIA_TYPE", failure { html.prepare(policy, "GET", "/api/bots", emptyMap(), null).execute() })
    }

    @Test fun cancellationAndOversizedHeadersFailClosed() {
        val http = BotNativeWorkspaceHttp("https://bot.example", token, client { chain -> reply(chain, 200, "{}") })
        val pending = http.prepare(policy, "GET", "/api/bots", emptyMap(), null)
        pending.cancel()
        assertEquals("CANCELLED", failure { pending.execute() })
        val largeHeaders = BotNativeWorkspaceHttp("https://bot.example", token, client { chain ->
            reply(chain, 200, "{}").newBuilder().header("X-Large", "x".repeat(17 * 1024)).build()
        })
        assertEquals("TOO_LARGE", failure { largeHeaders.prepare(policy, "GET", "/api/bots", emptyMap(), null).execute() })
    }
    @Test fun notModifiedRequiresConditionalGetAndReturnsNoBody() {
        val http = BotNativeWorkspaceHttp("https://bot.example", token, client { chain ->
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(304).message("not modified")
                .header("ETag", "\"fixture\"").header("Content-Length", "42").body(ByteArray(0).toResponseBody()).build()
        })
        val result = http.prepare(policy, "GET", "/api/bots", mapOf("if-none-match" to "\"fixture\""), null).execute()
        assertEquals(304, result.status); assertEquals("\"fixture\"", result.headers["etag"]); assertEquals(0, result.body.size)
        assertEquals("REDIRECT_REFUSED", failure { http.prepare(policy, "GET", "/api/bots", emptyMap(), null).execute() })
        assertEquals("REDIRECT_REFUSED", failure { http.prepare(policy, "POST", "/api/bots/b/read", mapOf("content-type" to "application/json", "if-none-match" to "\"fixture\""), "{}".toByteArray()).execute() })
    }
    @Test fun emptyNoContentStatusesNeedNoMime() {
        var status = 204
        val http = BotNativeWorkspaceHttp("https://bot.example", token, client { chain ->
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(status).message("empty").body(ByteArray(0).toResponseBody()).build()
        })
        assertEquals(0, http.prepare(policy, "GET", "/api/bots", emptyMap(), null).execute().body.size)
        status = 205
        assertEquals(0, http.prepare(policy, "GET", "/api/bots", emptyMap(), null).execute().body.size)
    }
    @Test fun invalidBodyOnNoContentStatusIsRejected() {
        val http = BotNativeWorkspaceHttp("https://bot.example", token, client { chain ->
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(304).message("not modified")
                .body("unexpected".toResponseBody()).build()
        })
        assertEquals("INVALID_RESPONSE", failure { http.prepare(policy, "GET", "/api/bots", mapOf("if-none-match" to "revision"), null).execute() })
    }
}
