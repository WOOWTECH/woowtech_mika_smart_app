package com.wangzan101.mika.core.woowbot.push

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.*
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.TimeUnit

/** A captured native identity. Neither credential nor identity is included in its string representation. */
class BotNativePushCredentials(
    val serviceId: String, val origin: String, val accessToken: String,
    val sessionId: String, val environmentId: String,
) {
    init {
        require(UUID.fromString(serviceId).toString() == serviceId)
        val url = origin.toHttpUrl()
        require(url.isHttps && url.username.isEmpty() && url.password.isEmpty() && url.encodedPath == "/" &&
            url.query == null && url.fragment == null && origin == url.toString().removeSuffix("/"))
        require(accessToken.length in 1..4096 && accessToken.all { it.code in 33..126 })
        require(listOf(sessionId, environmentId).all { it.length in 1..512 && it.all { c -> c.code in 33..126 } })
    }
    val binding = BotPushBinding(serviceId, MessageDigest.getInstance("SHA-256")
        .digest(JsonArray(listOf("native-bearer-v1", origin, environmentId, sessionId).map(::JsonPrimitive))
            .toString().toByteArray()).joinToString("") { "%02x".format(it) })
}

fun interface BotNativePushTransport {
    suspend fun request(credentials: BotNativePushCredentials, method: String, path: String,
        body: String?, beforeSend: suspend () -> Unit): BotPushHttpResponse
}

/** Dedicated direct HTTPS client, without ambient cookies, browser headers, redirects or retry logging. */
class BotNativePushOkHttpTransport : BotNativePushTransport {
    private val client = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
        .retryOnConnectionFailure(false).callTimeout(20, TimeUnit.SECONDS).build()

    internal fun buildRequest(credentials: BotNativePushCredentials, method: String, path: String, body: String?): Request {
        val discovery = method == "GET" && path == "/api/auth/session" && body == null
        val device = path == BotNativePushHttpApi.PATH &&
            ((method == "GET" && body == null) || (method == "PUT" && body != null))
        val revoke = method == "DELETE" && path == "${BotNativePushHttpApi.PATH}?serviceId=${credentials.serviceId}" && body == null
        require(discovery || device || revoke)
        val builder = Request.Builder().url(credentials.origin + path)
            .header("Authorization", "Bearer ${credentials.accessToken}").header("Accept", "application/json")
        if (!discovery) builder.header("X-Woowtech-Session-Id", credentials.sessionId)
            .header("X-Woowtech-Environment-Id", credentials.environmentId)
        return builder.method(method, body?.toRequestBody("application/json".toMediaType())).build()
    }

    override suspend fun request(credentials: BotNativePushCredentials, method: String, path: String,
        body: String?, beforeSend: suspend () -> Unit): BotPushHttpResponse = withContext(Dispatchers.IO) {
        val request = buildRequest(credentials, method, path, body)
        beforeSend()
        currentCoroutineContext().ensureActive()
        client.newCall(request).execute().use { response ->
            val source = response.body?.source() ?: error("Missing push response")
            source.request(65_537L)
            check(source.buffer.size <= 65_536L) { "Oversize push response" }
            BotPushHttpResponse(response.code, source.readUtf8())
        }
    }
}

/** Not connected to the app lifecycle until native notification routing and safe logout are integrated. */
class BotNativePushHttpApi(
    private val transport: BotNativePushTransport,
    private val resolve: suspend (BotPushBinding) -> BotNativePushCredentials?,
    private val isCurrent: suspend (BotNativePushCredentials) -> Boolean,
    private val tokenIsCurrent: () -> Boolean,
) : BotPushDeviceApi {
    /** Pin an environment only after the authenticated session matches the one returned by pairing. */
    suspend fun identify(serviceId: String, origin: String, accessToken: String, pairedSessionId: String,
        pinnedEnvironmentId: String?): BotNativePushCredentials {
        val probe = BotNativePushCredentials(serviceId, origin, accessToken, pairedSessionId, pinnedEnvironmentId ?: "unbound")
        val response = transport.request(probe, "GET", "/api/auth/session", null) {}
        if (response.status != 200) throw BotPushHttpException(response.status)
        val json = Json.parseToJsonElement(response.body).jsonObject
        if (json.text("kind") != "session" || json.text("via") != "bearer" ||
            (json["scopes"] as? JsonArray)?.contains(JsonPrimitive("client")) != true ||
            json["cookieOnly"] == JsonPrimitive(true)) throw BotPushNotReadyException()
        val actualSession = json.text("id") ?: throw BotPushNotReadyException()
        if (actualSession != pairedSessionId) throw BotPushStaleException()
        val environment = json.text("environmentId") ?: throw BotPushNotReadyException()
        if (pinnedEnvironmentId != null && pinnedEnvironmentId != environment) throw BotPushStaleException()
        return BotNativePushCredentials(serviceId, origin, accessToken, pairedSessionId, environment)
    }
    suspend fun discover(credentials: BotNativePushCredentials): Boolean {
        val response = transport.request(credentials, "GET", "/api/auth/session", null) {}
        if (response.status != 200) throw BotPushHttpException(response.status)
        val json = Json.parseToJsonElement(response.body).jsonObject
        if (json.text("kind") != "session" || json.text("via") != "bearer" ||
            (json["scopes"] as? JsonArray)?.contains(JsonPrimitive("client")) != true ||
            json["cookieOnly"] == JsonPrimitive(true)) throw BotPushNotReadyException()
        val id = json.text("id") ?: throw BotPushNotReadyException()
        val environment = json.text("environmentId") ?: throw BotPushNotReadyException()
        if (id != credentials.sessionId || environment != credentials.environmentId) throw BotPushStaleException()
        val cap = json["capabilities"] as? JsonObject
        val config = json["woowtechAndroidPush"] as? JsonObject
        if (cap?.get("woowtechAndroidPush") != JsonPrimitive(1) || config?.text("nativeDevicePath") != PATH ||
            config.text("nativeAuth") != "bearer" || config["nativeContractVersion"] != JsonPrimitive(1) ||
            config.text("payloadVersion") != "1") throw BotPushNotReadyException()
        return config["enabled"] == JsonPrimitive(true) && config["ready"] == JsonPrimitive(true)
    }
    private suspend fun credentials(binding: BotPushBinding): BotNativePushCredentials {
        val captured = resolve(binding) ?: throw BotPushStaleException()
        if (captured.binding != binding) throw BotPushStaleException()
        return captured
    }
    private suspend fun guard(credentials: BotNativePushCredentials) {
        currentCoroutineContext().ensureActive()
        if (!isCurrent(credentials) || !tokenIsCurrent()) throw BotPushStaleException()
    }
    override suspend fun register(binding: BotPushBinding, token: String) {
        require(token.length in 20..4096 && token.all { it.code in 33..126 })
        val c = credentials(binding)
        require(token != c.accessToken) { "FCM token must differ from access token" }
        if (!discover(c)) throw BotPushNotReadyException()
        guard(c)
        val body = buildJsonObject {
            put("v", 1); put("platform", "fcm"); put("serviceId", c.serviceId); put("token", token)
        }.toString()
        require(body.toByteArray(Charsets.UTF_8).size <= 8192)
        val result = transport.request(c, "PUT", PATH, body) { guard(c) }
        guard(c)
        if (result.status == 503 && runCatching { Json.parseToJsonElement(result.body).jsonObject.text("code") == "push_not_ready" }.getOrDefault(false))
            throw BotPushNotReadyException()
        validate(result, c.serviceId, true)
    }
    override suspend fun revoke(binding: BotPushBinding) {
        val c = credentials(binding)
        // Discovery checks the originally captured session and environment; readiness is irrelevant to cleanup.
        discover(c)
        validate(transport.request(c, "DELETE", "$PATH?serviceId=${c.serviceId}", null) {}, null, false)
    }
    suspend fun get(binding: BotPushBinding): JsonObject {
        val c = credentials(binding)
        discover(c)
        val response = transport.request(c, "GET", PATH, null) {}
        if (response.status != 200) throw BotPushHttpException(response.status)
        val obj = Json.parseToJsonElement(response.body).jsonObject
        check(obj.keys == RESPONSE_KEYS && obj["v"] == JsonPrimitive(1))
        val state = obj.text("state")
        check(state in setOf("absent", "pending", "registered") && obj["registered"] == JsonPrimitive(state == "registered"))
        if (state == "absent") check(obj["serviceId"] == JsonNull && obj["registrationId"] == JsonNull)
        else check(obj.text("serviceId") == c.serviceId && uuid(obj.text("registrationId")))
        return obj
    }
    private fun validate(response: BotPushHttpResponse, serviceId: String?, registered: Boolean) {
        if (response.status != 200) throw BotPushHttpException(response.status)
        val obj = Json.parseToJsonElement(response.body).jsonObject
        check(obj.keys == RESPONSE_KEYS && obj["v"] == JsonPrimitive(1) && obj["registered"] == JsonPrimitive(registered))
        check(obj.text("state") == if (registered) "registered" else "absent")
        if (registered) check(obj.text("serviceId") == serviceId && uuid(obj.text("registrationId")))
        else check(obj["serviceId"] == JsonNull && obj["registrationId"] == JsonNull)
    }
    companion object {
        const val PATH = "/api/woowtech/android-push/native-device"
        private val RESPONSE_KEYS = setOf("v", "serviceId", "registrationId", "state", "registered")
    }
}
private fun JsonObject.text(key: String): String? = (get(key) as? JsonPrimitive)?.takeIf { it.isString }?.content
private fun uuid(value: String?): Boolean = value != null && runCatching { UUID.fromString(value).toString() == value }.getOrDefault(false)
