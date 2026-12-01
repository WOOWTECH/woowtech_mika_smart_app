package com.wangzan101.mika.woowbot

import java.util.concurrent.TimeUnit
import okhttp3.CookieJar
import okhttp3.OkHttpClient
import okhttp3.Request

/** Candidate identity discovery only; does not authorize a workspace or verify its profile. */
internal class BotNativeSessionIdentity(private val client: OkHttpClient = defaultClient) {
    enum class Failure { LOCAL_UNAVAILABLE, UNAUTHORIZED, FORBIDDEN, UNAVAILABLE, INVALID_RESPONSE, CHANGED }
    sealed class Result {
        class Checked internal constructor(val connectionId: String, val origin: String,
            val environmentId: String, val sessionId: String, val scopes: Set<String>, val expiresAt: Long) : Result() {
            override fun toString() = "Checked([redacted])"
        }
        class Rejected(val reason: Failure) : Result()
    }

    /** current() and clock() are trusted native dependencies, never renderer input. A Checked result
     * is a point-in-time observation, not a lease: the owner must synchronize and revalidate it
     * with selection, revocation, scope and expiry at every actual authorization boundary. */
    fun check(captured: BotNativeConnection, current: () -> BotNativeConnection?, clock: () -> Long): Result {
        fun reject(reason: Failure) = Result.Rejected(reason)
        val origin = runCatching { BotOrigin.parse(captured.origin).value }.getOrNull()
        val env = captured.environmentId?.takeIf(::identity)
        if (origin != captured.origin || !captured.origin.startsWith("https://") || env == null ||
            captured.id.isBlank() || captured.retired || !captured.verified || !captured.environmentFromPairing ||
            captured.token.isBlank() || captured.token.length > 4096 || captured.token.any { it.code !in 0x21..0x7e })
            return reject(Failure.LOCAL_UNAVAILABLE)
        val stored = parse(captured.session.toByteArray(Charsets.UTF_8)) ?: return reject(Failure.LOCAL_UNAVAILABLE)
        val storedId = (stored["id"] as? String)?.takeIf(::identity) ?: return reject(Failure.LOCAL_UNAVAILABLE)
        val storedScopes = scopes(stored["scopes"]) ?: return reject(Failure.LOCAL_UNAVAILABLE)
        if ("client" !in storedScopes || (stored["expiresAt"] as? Long)?.let { it > 0 } != true)
            return reject(Failure.LOCAL_UNAVAILABLE)
        if (runCatching { current() == captured }.getOrDefault(false).not()) return reject(Failure.CHANGED)
        val request = Request.Builder().url("$origin/api/auth/session")
            .header("Authorization", "Bearer ${captured.token}").header("Accept", "application/json")
            .header("Cache-Control", "no-store").get().build()
        val response = try {
            // Even a supplied test client cannot enable cookies, redirects, retries or a cache.
            client.newBuilder().followRedirects(false).followSslRedirects(false).retryOnConnectionFailure(false)
                .cookieJar(CookieJar.NO_COOKIES).cache(null).callTimeout(20, TimeUnit.SECONDS).build()
                .newCall(request).execute()
        } catch (_: Exception) { return reject(Failure.UNAVAILABLE) }
        response.use {
            if (!runCatching { current() == captured }.getOrDefault(false)) return reject(Failure.CHANGED)
            when (it.code) {
                401 -> return reject(Failure.UNAUTHORIZED)
                403 -> return reject(Failure.FORBIDDEN)
                200 -> Unit
                else -> return reject(Failure.UNAVAILABLE)
            }
            val body = it.body ?: return reject(Failure.INVALID_RESPONSE)
            val bytes = try {
                if (body.contentLength() > MAX_BYTES) return reject(Failure.INVALID_RESPONSE)
                val source = body.source(); source.request(MAX_BYTES + 1L)
                if (source.buffer.size > MAX_BYTES) return reject(Failure.INVALID_RESPONSE)
                source.readByteArray()
            } catch (_: Exception) { return reject(Failure.UNAVAILABLE) }
            val remote = parse(bytes) ?: return reject(Failure.INVALID_RESPONSE)
            val scopes = scopes(remote["scopes"]) ?: return reject(Failure.INVALID_RESPONSE)
            val expiry = remote["expiresAt"] as? Long ?: return reject(Failure.INVALID_RESPONSE)
            val now = runCatching(clock).getOrNull() ?: return reject(Failure.LOCAL_UNAVAILABLE)
            if (remote["kind"] != "session" || remote["via"] != "bearer" || remote["id"] != storedId ||
                remote["environmentId"] != env || scopes != storedScopes || "client" !in scopes || now < 0 || expiry <= now)
                return reject(Failure.INVALID_RESPONSE)
            if (!runCatching { current() == captured }.getOrDefault(false)) return reject(Failure.CHANGED)
            return Result.Checked(captured.id, origin, env, storedId, scopes, expiry)
        }
    }

    private fun parse(bytes: ByteArray): Map<*, *>? = runCatching {
        BotNativeIdentityJson.parse(bytes, MAX_BYTES) as? Map<*, *>
    }.getOrNull()
    private fun identity(s: String) = s.length in 1..256 && s.none { it.isWhitespace() || it.isISOControl() }
    private fun scopes(value: Any?): Set<String>? {
        val list = value as? List<*> ?: return null
        if (list.isEmpty() || list.size > 16 || list.any { it !is String || it !in setOf("client", "admin") } || list.distinct().size != list.size) return null
        return list.map { it as String }.toSet()
    }
    companion object {
        private const val MAX_BYTES = 64 * 1024
        private val defaultClient = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
            .retryOnConnectionFailure(false).cookieJar(CookieJar.NO_COOKIES).build()
    }
}
