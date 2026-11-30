package com.wangzan101.mika.woowbot

import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Test

class PairingExchangeAuditTest {
    @Test fun countsOnlyPairingPostsAcrossRedirectsWithoutQueries() {
        MockWebServer().use { server ->
            server.start()
            PairingExchangeAudit.reset()
            val client = OkHttpClient.Builder().addNetworkInterceptor(PairingExchangeAudit.interceptor(enabled = true)).build()
            server.enqueue(MockResponse().setResponseCode(307).addHeader("Location", "/api/pair?ignored=1"))
            server.enqueue(MockResponse().setResponseCode(200))
            val request = Request.Builder().url(server.url("/api/auth/pair?ignored=1"))
                .post("test".toRequestBody()).build()
            client.newCall(request).execute().close()
            assertEquals(1 to 1, PairingExchangeAudit.counts())
            server.enqueue(MockResponse().setResponseCode(200))
            client.newCall(Request.Builder().url(server.url("/api/auth/pair")).build()).execute().close()
            assertEquals(1 to 1, PairingExchangeAudit.counts())
        }
    }

    @Test fun disabledCounterDoesNotRecordRequests() {
        MockWebServer().use { server ->
            server.start()
            PairingExchangeAudit.reset()
            server.enqueue(MockResponse().setResponseCode(200))
            val client = OkHttpClient.Builder().addNetworkInterceptor(PairingExchangeAudit.interceptor(enabled = false)).build()
            client.newCall(Request.Builder().url(server.url("/api/auth/pair")).post("test".toRequestBody()).build())
                .execute().close()
            assertEquals(0 to 0, PairingExchangeAudit.counts())
        }
    }
}
