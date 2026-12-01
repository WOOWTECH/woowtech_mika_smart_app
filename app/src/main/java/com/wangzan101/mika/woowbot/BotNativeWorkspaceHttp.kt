package com.wangzan101.mika.woowbot

import java.io.IOException
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets
import java.util.Locale
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLException
import kotlinx.serialization.json.Json
import okhttp3.Authenticator
import okhttp3.Call
import okhttp3.CookieJar
import okhttp3.Callback
import okhttp3.Dispatcher
import okhttp3.EventListener
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

/** Candidate JSON transport. Frame/session/generation checks and concurrency belong to its future caller. */
internal class BotNativeWorkspaceHttp(origin: String, private val token: String, client: OkHttpClient = OkHttpClient()) {
    private val origin = BotOrigin.parse(origin).also { require(it.value.startsWith("https://")) }.value
    private val client = client.newBuilder().dispatcher(Dispatcher().apply { maxRequests = 8; maxRequestsPerHost = 8 })
        .eventListener(EventListener.NONE).cookieJar(CookieJar.NO_COOKIES).cache(null)
        .authenticator(Authenticator.NONE).proxyAuthenticator(Authenticator.NONE).followRedirects(false).followSslRedirects(false)
        .retryOnConnectionFailure(false).callTimeout(30, TimeUnit.SECONDS).build()

    init { require(token.isNotBlank() && token.none { it.isISOControl() }) }

    /** Only fixed error codes leave the broker; neither payloads nor credentials belong in errors. */
    class Failure(val code: String, val httpStatus: Int? = null) : IOException(code)
    /** Distinct from other SESSION_ENDED causes: constructed only on an upstream HTTP 401. */
    class UpstreamUnauthorized : IOException()
    class Response(val status: Int, val headers: Map<String, String>, val body: ByteArray)

    fun prepare(verifiedPolicy: String?, method: String, target: String, headers: Map<String, String>, body: ByteArray?): Pending {
        // The real session identifier must never be sent to the renderer. The future hello handler projects it instead.
        if (target.substringBefore('?') == "/api/auth/session") throw Failure("UNSUPPORTED_OPERATION")
        val clean = linkedMapOf<String, String>()
        var headerSize = 0
        for ((key, value) in headers) {
            val name = key.lowercase(Locale.ROOT)
            if (name !in REQUEST_HEADERS || clean.containsKey(name) || value.any { it.isISOControl() && it != '\t' }) throw Failure("INVALID_REQUEST")
            val valueSize = value.toByteArray(Charsets.UTF_8).size
            val size = name.toByteArray(Charsets.UTF_8).size + valueSize
            headerSize += size
            if (valueSize > HEADER_VALUE_LIMIT || headerSize > REQUEST_HEADER_LIMIT) throw Failure("TOO_LARGE")
            clean[name] = value
        }
        if (!BotNativeWorkspaceRoutes.allows(verifiedPolicy, "request", method, target, clean["content-type"]))
            throw Failure("FORBIDDEN_ROUTE")
        if (body != null && body.size > REQUEST_LIMIT) throw Failure("TOO_LARGE")
        if (method == "GET" && body != null) throw Failure("INVALID_REQUEST")
        if (method == "POST" && body == null) throw Failure("INVALID_REQUEST")
        if (body != null && !validJson(body)) throw Failure("INVALID_REQUEST")
        val request = Request.Builder().url(origin + target).header("Authorization", "Bearer $token")
        clean.forEach { (key, value) -> request.header(key, value) }
        if (method == "GET") request.get() else request.post(body!!.toRequestBody())
        return Pending(client.newCall(request.build()))
    }

    class Pending internal constructor(private val call: Call) {
        fun cancel() = call.cancel()
        fun execute(): Response = try {
            call.execute().use { response ->
                if (response.code == 401) throw UpstreamUnauthorized()
                try { readResponse(response) } catch (e: Failure) {
                    // A non-JSON upload refusal cannot be returned as a JSON response body.
                    // Preserve its actual status without exposing the unvalidated body.
                    if (response.code == 403) throw Failure(e.code, 403) else throw e
                }
            }
        } catch (error: UpstreamUnauthorized) { throw error }
          catch (error: Failure) { throw error }
          catch (_: SSLException) { throw Failure("TLS_FAILURE") }
          catch (_: IOException) { throw Failure(if (call.isCanceled()) "CANCELLED" else "NETWORK_FAILURE") }

        /** OkHttp enqueue only initiates work; response reading runs on its dispatcher thread. */
        fun enqueue(complete: (Result<Response>) -> Unit) {
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    val code = if (call.isCanceled()) "CANCELLED" else if (e is SSLException) "TLS_FAILURE" else "NETWORK_FAILURE"
                    complete(Result.failure(Failure(code)))
                }
                override fun onResponse(call: Call, response: okhttp3.Response) {
                    val result = try { Result.success(response.use {
                        // Authentication failure must win over body MIME, size or JSON errors.
                        if (it.code == 401) throw UpstreamUnauthorized()
                        readResponse(it)
                    }) }
                        catch (e: UpstreamUnauthorized) { Result.failure(e) }
                        catch (e: Failure) { Result.failure(e) }
                        catch (_: SSLException) { Result.failure(Failure("TLS_FAILURE")) }
                        catch (_: IOException) { Result.failure(Failure(if (call.isCanceled()) "CANCELLED" else "NETWORK_FAILURE")) }
                        catch (_: Exception) { Result.failure(Failure("NETWORK_FAILURE")) }
                    complete(result)
                }
            })
        }

        private fun readResponse(response: okhttp3.Response): Response {
            val conditionalNotModified = response.code == 304 && call.request().method == "GET" &&
                call.request().header("If-None-Match") != null
            if (response.code in 300..399 && !conditionalNotModified) throw Failure("REDIRECT_REFUSED")
            // OkHttp has already parsed these headers. This is not a parser-before-allocation hard limit.
            var networkBytes = 0
            val exposed = linkedMapOf<String, String>()
            var exposedBytes = 0
            for (i in 0 until response.headers.size) {
                val name = response.headers.name(i).lowercase(Locale.ROOT)
                val value = response.headers.value(i)
                val bytes = name.toByteArray(Charsets.UTF_8).size + value.toByteArray(Charsets.UTF_8).size
                networkBytes += bytes
                if (networkBytes > NETWORK_HEADERS_LIMIT) throw Failure("TOO_LARGE")
                if (name in RESPONSE_HEADERS) {
                    if (exposed.containsKey(name) || value.any { it.isISOControl() && it != '\t' } ||
                        value.toByteArray(Charsets.UTF_8).size > HEADER_VALUE_LIMIT) throw Failure("INVALID_REQUEST")
                    exposedBytes += bytes
                    if (exposedBytes > RESPONSE_HEADERS_LIMIT) throw Failure("TOO_LARGE")
                    exposed[name] = value
                }
            }
            // HTTP explicitly forbids bodies for these statuses; 304 is accepted only for conditional GET.
            if (response.code == 204 || response.code == 205 || conditionalNotModified) {
                val source = response.body?.source()
                if (source != null && source.request(1)) throw Failure("INVALID_RESPONSE")
                return Response(response.code, exposed, byteArrayOf())
            }
            if (response.body == null || !JSON_TYPE.matches(exposed["content-type"].orEmpty()))
                throw Failure("UNSUPPORTED_MEDIA_TYPE")
            val source = response.body!!.source()
            source.request(RESPONSE_LIMIT + 1L)
            if (source.buffer.size > RESPONSE_LIMIT) throw Failure("TOO_LARGE")
            val bytes = source.readByteArray()
            if (!validJson(bytes)) throw Failure("UNSUPPORTED_MEDIA_TYPE")
            return Response(response.code, exposed, bytes)
        }

    }

    companion object {
        private const val REQUEST_LIMIT = 1024 * 1024
        private const val RESPONSE_LIMIT = 2 * 1024 * 1024
        private const val REQUEST_HEADER_LIMIT = 4096
        private const val RESPONSE_HEADERS_LIMIT = 8192
        private const val NETWORK_HEADERS_LIMIT = 16384
        private const val HEADER_VALUE_LIMIT = 2048
        private val REQUEST_HEADERS = setOf("accept", "content-type", "if-match", "if-none-match")
        private val RESPONSE_HEADERS = setOf("content-type", "content-length", "etag", "cache-control", "content-disposition", "x-content-type-options")
        private val JSON_TYPE = Regex("application/json(?:[ \\t]*;[ \\t]*charset[ \\t]*=[ \\t]*utf-8)?", RegexOption.IGNORE_CASE)
        private fun validJson(bytes: ByteArray): Boolean = runCatching {
            val text = StandardCharsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes)).toString()
            Json.parseToJsonElement(text)
        }.isSuccess
    }
}
