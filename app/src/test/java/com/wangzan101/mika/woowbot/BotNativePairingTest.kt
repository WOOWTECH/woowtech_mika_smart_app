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

class BotNativePairingTest {
    private val sample = "7KQ2M9XDH4TP"

    @Test fun qrAndManualUseTheSameOriginAndCodeWithoutRedeeming() {
        val qr = BotPairingInvite.qr("https://bot.example/pair#code=$sample")
        val manual = BotPairingInvite.manual("https://bot.example/", "7kq2-m9xd-h4tp")
        assertEquals(manual.origin, qr.origin)
        assertEquals(manual.code, qr.code)
        assertFalse(qr.toString().contains(sample))
    }

    @Test fun rejectsAmbiguousAndUnsafeInvitations() {
        listOf(
            "https://bot.example/pair?code=$sample", "https://bot.example/other#code=$sample",
            "https://user@bot.example/pair#code=$sample", "http://bot.example/pair#code=$sample",
            "https://bot.example/pair#code=$sample&other=1", "https://bot.example/pair#token=$sample",
            "openmausbot://pair?address=https%3A%2F%2Fbot.example&token=unknown",
            "openmausbot://pair?address=https%3A%2F%2Fbot.example&code=$sample&e2e=unknown",
        ).forEach { assertTrue("accepted unsafe input", runCatching { BotPairingInvite.qr(it) }.isFailure) }
    }

    @Test fun legacyNamedCodeAndVerifiedPairingCredentialAreAccepted() {
        val address = "https%3A%2F%2Fbot.example"
        val secret = "omb_pair_" + "a".repeat(43)
        assertEquals(sample, BotPairingInvite.qr("openmausbot://pair?address=$address&code=$sample").code)
        assertEquals(secret, BotPairingInvite.qr("openmausbot://pair?address=$address&token=$secret").code)
        assertEquals(secret, BotPairingInvite.qr("openmausbot://pair?address=$address&token=$secret&name=Example").code)
    }

    @Test fun confirmationSendsExactNativeRequestOnlyOnce() {
        val calls = AtomicInteger()
        val client = client { chain ->
            calls.incrementAndGet()
            assertEquals("https://bot.example/api/auth/pair", chain.request().url.toString())
            assertNull(chain.request().header("Cookie"))
            val buffer = okio.Buffer()
            chain.request().body!!.writeTo(buffer)
            assertEquals("{\"code\":\"$sample\",\"label\":\"Android test\"}", buffer.readUtf8())
            response(chain, 200, "{\"token\":\"test-token\",\"session\":{\"id\":\"test\"}}")
        }
        val invite = BotPairingInvite.qr("https://bot.example/pair#code=$sample")
        val attempt = BotPairingAttempt(invite, client)
        assertEquals(0, calls.get())
        assertEquals("test-token", attempt.redeem("Android test").token)
        assertTrue(runCatching { attempt.redeem("Android test") }.isFailure)
        assertEquals(1, calls.get())
    }

    @Test fun usedCodeAndRedirectDoNotProduceSessionOrRetry() {
        for (status in listOf(401, 302)) {
            val calls = AtomicInteger()
            val attempt = BotPairingAttempt(BotPairingInvite.manual("https://bot.example", sample), client { chain ->
                calls.incrementAndGet(); response(chain, status, "{}")
            })
            assertTrue(runCatching { attempt.redeem("Android test") }.isFailure)
            assertTrue(runCatching { attempt.redeem("Android test") }.isFailure)
            assertEquals(1, calls.get())
        }
    }

    @Test fun malformedTokenIsAnAmbiguousPairingFailureAndCannotBeRedeemedAgain() {
        for (token in listOf("{}", "[]", "123", "true", "null")) {
            val calls = AtomicInteger()
            val attempt = BotPairingAttempt(BotPairingInvite.manual("https://bot.example", sample), client { chain ->
                calls.incrementAndGet()
                response(chain, 200, "{\"token\":$token,\"session\":{}}")
            })
            val failure = runCatching { attempt.redeem("Android test") }.exceptionOrNull()
            assertTrue("invalid token must be a pairing failure", failure is BotPairingFailure)
            assertEquals(BotPairingFailure.Kind.INVALID_RESPONSE, (failure as BotPairingFailure).kind)
            assertTrue(runCatching { attempt.redeem("Android test") }.isFailure)
            assertEquals(1, calls.get())
        }
    }

    @Test fun nativeApiUsesBearerHeaderWithoutBrowserCookies() {
        val calls = AtomicInteger()
        val client = client { chain ->
            calls.incrementAndGet()
            assertEquals("/api/bots?messages=50", chain.request().url.encodedPath + "?" + chain.request().url.encodedQuery)
            assertEquals("Bearer example-token", chain.request().header("Authorization"))
            assertNull(chain.request().header("Cookie"))
            response(chain, 200, "{\"bots\":[]}")
        }
        val entry = BotNativeConnection("id", "https://bot.example", "example-token", "{}")
        BotNativeApi(entry, client).bots()
        assertEquals(1, calls.get())
        assertFalse(entry.toString().contains("example-token"))
    }

    @Test fun nativeApiRejectsAResponseWithoutABotList() {
        val entry = BotNativeConnection("id", "https://bot.example", "example-token", "{}")
        listOf("{}", "{\"bots\":{}}").forEach { body ->
            val client = client { chain -> response(chain, 200, body) }
            assertTrue(runCatching { BotNativeApi(entry, client).bots() }.isFailure)
        }
    }

    @Test fun streamDisplaysAssistantDeltasAndIgnoresReasoning() {
        val first = """{"kind":"runtime","event":{"threadId":"t1","itemId":"i1","type":"content.delta","streamKind":"assistant_text","delta":"hello "}}"""
        val second = first.replace("hello ", "world")
        val reasoning = first.replace("assistant_text", "reasoning_text").replace("hello ", "private")
        val state = BotLiveReply.update(BotLiveReply.update(BotLiveReply.update(emptyList(), first), reasoning), second)
        assertEquals(listOf(BotLiveReply.Item("t1", "i1", "hello world")), state)
        val completed = """{"kind":"runtime","event":{"threadId":"t1","itemId":"i1","type":"item.completed","itemType":"assistant_text","text":"hello world!"}}"""
        assertEquals("hello world!", BotLiveReply.update(state, completed).single().text)
    }

    private fun client(interceptor: Interceptor): OkHttpClient = OkHttpClient.Builder()
        .followRedirects(false).retryOnConnectionFailure(false).addInterceptor(interceptor).build()
    private fun response(chain: Interceptor.Chain, status: Int, body: String): Response = Response.Builder()
        .request(chain.request()).protocol(Protocol.HTTP_1_1).code(status).message("test")
        .body(body.toResponseBody("application/json".toMediaType())).build()
}
