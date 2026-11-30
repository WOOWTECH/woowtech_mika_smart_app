package com.wangzan101.mika.woowbot

import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put
import okhttp3.Call
import okhttp3.Callback
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response

/** Native endpoints only. Credentials never enter a URL, WebView, or cookie jar. */
internal class BotNativeApi(private val connection: BotNativeConnection, private val client: OkHttpClient = defaultClient) {
    private fun request(path: String): Request.Builder {
        require(path.startsWith("/api/") && !path.contains("..") && !path.contains('\\'))
        return Request.Builder().url(connection.origin + path).header("Authorization", "Bearer ${connection.token}")
    }

    // The server returns the complete history when messages is omitted. Request a bounded page.
    fun bots(): JsonObject = execute(request("/api/bots?messages=50").get().build()).also {
        if (it["bots"] !is JsonArray) throw IOException("invalid bots response")
    }

    /** Acknowledgement transfers pending push cleanup to the server's session-revocation hook. */
    fun logout() {
        val request = request("/api/auth/logout").post("{}".toRequestBody(JSON)).build()
        client.newBuilder().callTimeout(20, TimeUnit.SECONDS).build().newCall(request).execute().use {
            if (!it.isSuccessful) throw IOException("logout failed: ${it.code}")
        }
    }

    fun send(botId: String, threadId: String, text: String): JsonObject {
        require(botId.matches(ID) && threadId.matches(ID) && text.isNotBlank())
        val body = buildJsonObject { put("text", text); put("threadId", threadId) }.toString()
        return execute(request("/api/bots/$botId/messages").post(body.toRequestBody(JSON)).build())
    }

    private fun execute(request: Request): JsonObject = client.newCall(request).execute().use { response ->
        if (!response.isSuccessful) throw IOException("service request failed: ${response.code}")
        val body = response.body ?: throw IOException("empty response")
        val source = body.source()
        source.request(MAX_RESPONSE + 1L)
        if (source.buffer.size > MAX_RESPONSE) throw IOException("response too large")
        Json.parseToJsonElement(source.readUtf8()).jsonObject
    }

    /** Caller owns the returned call, and must cancel it when the screen goes away. */
    fun events(onFrame: (String) -> Unit, onClosed: () -> Unit): Call {
        val call = client.newBuilder().readTimeout(60, TimeUnit.SECONDS).build()
            .newCall(request("/api/events").header("Accept", "text/event-stream").get().build())
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) = onClosed()
            override fun onResponse(call: Call, response: Response) {
                try {
                    response.use {
                        if (!it.isSuccessful || !it.header("Content-Type").orEmpty().startsWith("text/event-stream")) return@use
                        val source = it.body?.source() ?: return@use
                        while (!call.isCanceled()) {
                            val line = source.readUtf8LineStrict(256 * 1024L)
                            if (line.startsWith("data:")) onFrame(line.removePrefix("data:").trimStart())
                        }
                    }
                } catch (_: IOException) { /* reconnect is controlled by the caller */ }
                finally { onClosed() }
            }
        })
        return call
    }

    companion object {
        private val ID = Regex("[A-Za-z0-9_-]{1,128}")
        private val JSON = "application/json; charset=utf-8".toMediaType()
        private const val MAX_RESPONSE = 4 * 1024 * 1024
        private val defaultClient = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
            .retryOnConnectionFailure(false).build()
    }
}
