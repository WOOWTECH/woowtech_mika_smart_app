package com.wangzan101.mika.woowbot

import okhttp3.OkHttpClient
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException

class BotNativeLogoutTest {
    @Test fun logoutUsesCapturedBearerAndNoBrowserCredentials() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setResponseCode(200).setBody("{}"))
            val connection = BotNativeConnection("11111111-1111-4111-8111-111111111111", server.url("/").toString().removeSuffix("/"),
                "synthetic-access-token", "{}")
            BotNativeApi(connection, OkHttpClient.Builder().followRedirects(false).build()).logout()
            val request = server.takeRequest()
            assertEquals("POST", request.method)
            assertEquals("/api/auth/logout", request.path)
            assertEquals("Bearer synthetic-access-token", request.getHeader("Authorization"))
            assertEquals("{}", request.body.readUtf8())
            assertTrue(request.getHeader("Content-Type")!!.startsWith("application/json"))
            for (name in listOf("Cookie", "Origin", "Sec-Fetch-Site")) assertNull(request.getHeader(name))
        }
    }
    @Test fun unsuccessfulLogoutIsNotAcknowledged() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setResponseCode(503))
            val connection = BotNativeConnection("11111111-1111-4111-8111-111111111111", server.url("/").toString().removeSuffix("/"),
                "synthetic-access-token", "{}")
            try { BotNativeApi(connection).logout(); fail("logout should fail") } catch (_: IOException) { }
        }
    }
}
