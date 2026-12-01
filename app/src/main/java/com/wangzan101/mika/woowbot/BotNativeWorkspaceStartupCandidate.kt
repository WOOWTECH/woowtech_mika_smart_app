package com.wangzan101.mika.woowbot

import java.net.URLDecoder
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.util.Base64
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** Unregistered request predicate. Inputs are not proof of profile, scope or session identity. */
internal object BotNativeWorkspaceStartupCandidate {
    const val POLICY = "woow.native-workspace.startup-client.v0.1"
    class Failure(val code: String) : Exception(code)
    data class Prepared(val canonicalPath: String, val body: ByteArray?)
    private fun deny(code: String): Nothing = throw Failure(code)
    private val getPaths = setOf("/api/themes/active", "/api/app-triggers", "/api/published-apps",
        "/api/config", "/api/routines", "/api/webhooks")
    private val mime = Regex("application/json(?:[ \\t]*;[ \\t]*charset[ \\t]*=[ \\t]*utf-8)?", RegexOption.IGNORE_CASE)
    private fun string(element: JsonElement?): String? = (element as? JsonPrimitive)?.takeIf { it.isString }?.content

    fun prepare(policy: String?, request: JsonElement?, nativeScopes: JsonElement?): Prepared {
        if (policy != POLICY) deny("UNSUPPORTED_ROUTE_POLICY")
        val scopes = (nativeScopes as? JsonArray)?.map { string(it) } ?: deny("FORBIDDEN_SCOPE")
        if (scopes.any { it !in setOf("client", "admin") } || "client" !in scopes || scopes.toSet().size != scopes.size) deny("FORBIDDEN_SCOPE")
        val obj = request as? JsonObject ?: deny("INVALID_REQUEST")
        if (obj.keys.any { it !in setOf("op", "method", "path", "contentType", "bodyBase64") }) deny("INVALID_REQUEST")
        val raw = string(obj["path"]) ?: deny("FORBIDDEN_ROUTE")
        val method = string(obj["method"])
        if (string(obj["op"]) != "request" || raw.length > 4096 || raw.any { it.code !in 0x21..0x7e || it == '\\' || it == '#' } || raw.count { it == '?' } > 1) deny("FORBIDDEN_ROUTE")
        val path = raw.substringBefore('?')
        val query = raw.substringAfter('?', "")
        if ((method != "GET" || path !in getPaths) && (method != "POST" || path != "/api/presence/active")) deny("FORBIDDEN_ROUTE")
        if ('?' in raw && query.isEmpty()) deny("FORBIDDEN_ROUTE")
        if (path == "/api/config" && "admin" in scopes) deny("PROJECTION_REQUIRED")
        if (query.length > 2048 || Regex("%(?![0-9a-fA-F]{2})").containsMatchIn(query)) deny("FORBIDDEN_ROUTE")
        val canonical = if (path == "/api/routines") {
            if ('&' in query || '=' !in query) deny("FORBIDDEN_ROUTE")
            // The only permitted decoded characters are ASCII; malformed UTF-8 cannot match.
            val key = runCatching { URLDecoder.decode(query.substringBefore('='), "UTF-8") }.getOrNull()
            val value = runCatching { URLDecoder.decode(query.substringAfter('='), "UTF-8") }.getOrNull()
            if (key != "since" || value == null || !Regex("0|[1-9][0-9]*").matches(value) ||
                (value.toLongOrNull() ?: Long.MAX_VALUE) > 9007199254740991L) deny("FORBIDDEN_ROUTE")
            "$path?since=$value"
        } else {
            if (query.isNotEmpty()) deny("FORBIDDEN_ROUTE")
            path
        }
        if (method == "GET") {
            if ("contentType" in obj || "bodyBase64" in obj) deny("INVALID_REQUEST")
            return Prepared(canonical, null)
        }
        val contentType = string(obj["contentType"])
        if (contentType == null || contentType.toByteArray(Charsets.UTF_8).size > 128 || !mime.matches(contentType)) deny("UNSUPPORTED_MEDIA_TYPE")
        val encoded = string(obj["bodyBase64"])?.takeIf { it.isNotEmpty() } ?: deny("INVALID_REQUEST")
        if (encoded.length > 4 * ((4096 + 2) / 3)) deny("TOO_LARGE")
        val bytes = try { Base64.getDecoder().decode(encoded) } catch (_: IllegalArgumentException) { deny("INVALID_REQUEST") }
        if (Base64.getEncoder().encodeToString(bytes) != encoded) deny("INVALID_REQUEST")
        if (bytes.size > 4096) deny("TOO_LARGE")
        val text = runCatching { Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes)).toString() }.getOrNull() ?: deny("INVALID_REQUEST")
        val fields = parseStringObject(text) ?: deny("INVALID_REQUEST")
        if (fields.keys.any { it !in setOf("source", "timeZone", "language", "threadId") } || fields["source"] !in setOf("desktop", "phone") ||
            fields["timeZone"]?.let { it.length > 128 || !Regex("(?:UTC|[A-Za-z][A-Za-z0-9_+\\-]*(?:/[A-Za-z0-9_+\\-]+)+)").matches(it) } == true ||
            fields["language"]?.let { !Regex("[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8}){0,3}").matches(it) } == true ||
            fields["threadId"]?.let { !Regex("[A-Za-z0-9_-]{1,100}").matches(it) } == true) deny("INVALID_REQUEST")
        return Prepared(canonical, bytes)
    }

    // Presence accepts a flat object with string values only. Decode keys before duplicate checks.
    private fun parseStringObject(text: String): Map<String, String>? {
        var i = 0
        fun ws() { while (i < text.length && text[i] in " \t\r\n") i++ }
        fun token(c: Char): Boolean { if (i >= text.length || text[i] != c) return false; i++; return true }
        fun readString(): String? {
            if (!token('"')) return null
            val out = StringBuilder()
            while (i < text.length) {
                val c = text[i++]
                if (c == '"') {
                    val s = out.toString(); var j = 0
                    while (j < s.length) {
                        val ch = s[j++]
                        if (ch.isHighSurrogate()) { if (j >= s.length || !s[j++].isLowSurrogate()) return null }
                        else if (ch.isLowSurrogate()) return null
                    }
                    return s
                }
                if (c.code < 0x20) return null
                if (c != '\\') { out.append(c); continue }
                if (i >= text.length) return null
                when (val escaped = text[i++]) {
                    '"', '\\', '/' -> out.append(escaped)
                    'b' -> out.append('\b'); 'f' -> out.append('\u000c'); 'n' -> out.append('\n')
                    'r' -> out.append('\r'); 't' -> out.append('\t')
                    'u' -> {
                        if (i + 4 > text.length) return null
                        val hex = text.substring(i, i + 4)
                        if (hex.any { it !in '0'..'9' && it !in 'a'..'f' && it !in 'A'..'F' }) return null
                        out.append(hex.toInt(16).toChar()); i += 4
                    }
                    else -> return null
                }
            }
            return null
        }
        ws(); if (!token('{')) return null; ws()
        val result = mutableMapOf<String, String>()
        if (token('}')) { ws(); return result.takeIf { i == text.length } }
        while (true) {
            ws(); val key = readString() ?: return null; ws(); if (!token(':')) return null
            ws(); val value = readString() ?: return null
            if (result.put(key, value) != null) return null
            ws(); if (token('}')) { ws(); return result.takeIf { i == text.length } }
            if (!token(',')) return null
        }
    }
}
