package com.wangzan101.mika.woowbot

import java.net.URI
import java.net.URLDecoder
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okio.BufferedSink

/** The credential is deliberately omitted from string representations. */
internal class BotPairingInvite private constructor(val origin: String, internal val code: String) {
    override fun toString(): String = "BotPairingInvite(origin=$origin, code=[redacted])"

    companion object {
        private val shortCode = Regex("[23456789ABCDEFGHJKLMNPQRSTUVWXYZ]{12}")
        private val credential = Regex("omb_pair_[A-Za-z0-9_-]{43}")

        fun manual(address: String, input: String): BotPairingInvite {
            val origin = BotOrigin.parse(address).value
            val value = input.trim()
            val normalized = if (credential.matches(value)) value else {
                require(value.matches(Regex("[A-Za-z0-9 -]+")))
                value.replace(" ", "").replace("-", "").uppercase(Locale.ROOT)
            }
            require(shortCode.matches(normalized) || credential.matches(normalized))
            return BotPairingInvite(origin, normalized)
        }

        fun qr(raw: String): BotPairingInvite {
            require(raw.length in 1..BotOrigin.MAX_URL && raw.none { it.isWhitespace() || it.isISOControl() || it == '\\' })
            val uri = URI(raw)
            if (uri.scheme == "https") {
                require(uri.rawUserInfo == null && uri.rawPath == "/pair" && uri.rawQuery == null)
                val fragment = requireNotNull(uri.rawFragment)
                require(fragment.startsWith("code=") && '&' !in fragment)
                val code = URLDecoder.decode(fragment.removePrefix("code="), "UTF-8")
                return manual("https://${uri.rawAuthority}", code)
            }
            require(uri.scheme == "openmausbot" && uri.rawAuthority == "pair" && uri.rawPath.isNullOrEmpty() && uri.rawFragment == null)
            val pairs = requireNotNull(uri.rawQuery).split('&').map {
                require('=' in it)
                it.substringBefore('=') to URLDecoder.decode(it.substringAfter('='), "UTF-8")
            }
            require(pairs.map { it.first }.distinct().size == pairs.size)
            val values = pairs.toMap()
            // The native MausBot link can include a display-only name. Do not silently discard
            // endpoint, encryption or other descriptors we cannot yet honour.
            val keys = values.keys - "name"
            require(keys == setOf("address", "code") || keys == setOf("address", "token"))
            values["name"]?.let { require(it.length in 1..128 && it.none(Char::isISOControl)) }
            val code = values["code"] ?: requireNotNull(values["token"]).also { require(credential.matches(it)) }
            return manual(requireNotNull(values["address"]), code)
        }
    }
}

internal class BotPairingSession private constructor(val token: String, val sessionJson: String,
    private val pairedOrigin: String?, val environmentId: String?) {
    constructor(token: String, sessionJson: String) : this(token, sessionJson, null, null)
    fun requireOrigin(origin: String) { require(pairedOrigin == null || pairedOrigin == origin) }
    fun pairedEnvironment(origin: String): String? = environmentId?.takeIf {
        pairedOrigin == origin && BotPairingIdentity.validStoredSession(sessionJson, it)
    }
    companion object {
        fun fromResponse(token: String, sessionJson: String, origin: String, bytes: ByteArray) =
            BotPairingSession(token, sessionJson, origin, BotPairingIdentity.environment(bytes, token, sessionJson))
    }
    override fun toString(): String = "BotPairingSession([redacted])"
}

internal class BotPairingFailure(val kind: Kind) : Exception() {
    enum class Kind { EXPIRED_OR_USED, RATE_LIMITED, UNAVAILABLE, TLS, INVALID_RESPONSE, OTHER }
}

/** An instance represents one confirmed attempt. It cannot redeem twice, including after an ambiguous network failure. */
internal class BotPairingAttempt(
    private val invite: BotPairingInvite,
    private val client: OkHttpClient = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
        .retryOnConnectionFailure(false).addNetworkInterceptor(PairingExchangeAudit.interceptor()).build(),
) {
    private val started = AtomicBoolean(false)

    fun redeem(label: String): BotPairingSession {
        check(started.compareAndSet(false, true))
        require(label.length in 1..80 && label.none { it.isISOControl() })
        val body = buildJsonObject { put("code", invite.code); put("label", label) }.toString()
        val encoded = body.toRequestBody("application/json; charset=utf-8".toMediaType())
        // HTTP 503 Retry-After: 0 can cause an OkHttp follow-up even with connection retries off.
        val oneShot = object : RequestBody() {
            override fun contentType() = encoded.contentType()
            override fun contentLength() = encoded.contentLength()
            override fun isOneShot() = true
            override fun writeTo(sink: BufferedSink) = encoded.writeTo(sink)
        }
        val request = Request.Builder().url(invite.origin + "/api/auth/pair").post(oneShot).build()
        try {
            client.newBuilder().callTimeout(20, java.util.concurrent.TimeUnit.SECONDS).build().newCall(request).execute().use { response ->
                if (!response.isSuccessful) throw BotPairingFailure(when (response.code) {
                    401, 404, 410 -> BotPairingFailure.Kind.EXPIRED_OR_USED
                    429 -> BotPairingFailure.Kind.RATE_LIMITED
                    else -> BotPairingFailure.Kind.OTHER
                })
                val responseBody = response.body ?: throw BotPairingFailure(BotPairingFailure.Kind.INVALID_RESPONSE)
                if (responseBody.contentLength() > 64 * 1024) throw BotPairingFailure(BotPairingFailure.Kind.INVALID_RESPONSE)
                val source = responseBody.source()
                source.request(64 * 1024 + 1L)
                if (source.buffer.size > 64 * 1024) throw BotPairingFailure(BotPairingFailure.Kind.INVALID_RESPONSE)
                val bytes = source.readByteArray()
                val obj = runCatching { Json.parseToJsonElement(bytes.toString(Charsets.UTF_8)).jsonObject }.getOrNull()
                    ?: throw BotPairingFailure(BotPairingFailure.Kind.INVALID_RESPONSE)
                val token = (obj["token"] as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull
                val session = obj["session"] as? kotlinx.serialization.json.JsonObject
                if (token.isNullOrBlank() || token.length > 4096 || token.any { it.isWhitespace() || it.isISOControl() } || session == null)
                    throw BotPairingFailure(BotPairingFailure.Kind.INVALID_RESPONSE)
                return BotPairingSession.fromResponse(token, session.toString(), invite.origin, bytes)
            }
        } catch (e: javax.net.ssl.SSLException) {
            throw BotPairingFailure(BotPairingFailure.Kind.TLS)
        } catch (e: java.io.IOException) {
            throw BotPairingFailure(BotPairingFailure.Kind.UNAVAILABLE)
        }
    }
}
