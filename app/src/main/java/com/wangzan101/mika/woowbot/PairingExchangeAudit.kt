package com.wangzan101.mika.woowbot

import com.wangzan101.mika.BuildConfig
import java.util.concurrent.atomic.AtomicInteger
import okhttp3.Interceptor

/** Debug-only, in-memory counts of network exchanges; no origin, query, headers or body are retained. */
internal object PairingExchangeAudit {
    private val authPair = AtomicInteger()
    private val legacyPair = AtomicInteger()

    internal fun interceptor(enabled: Boolean = BuildConfig.DEBUG): Interceptor = Interceptor { chain ->
        val request = chain.request()
        if (enabled && request.method == "POST") {
            when (request.url.encodedPath) {
                "/api/auth/pair" -> authPair.incrementAndGet()
                "/api/pair" -> legacyPair.incrementAndGet()
            }
        }
        chain.proceed(request)
    }

    internal fun reset() { authPair.set(0); legacyPair.set(0) }
    internal fun counts(): Pair<Int, Int> = authPair.get() to legacyPair.get()
}
