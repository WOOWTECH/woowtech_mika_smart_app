package com.wangzan101.mika.woowbot

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets
import java.util.Locale

/** Untrusted server metadata is display-only; never use it as a path. */
internal object BotNativeWorkspaceFilename {
    fun fromContentDisposition(values: List<String>): String {
        if (values.size != 1 || values[0].toByteArray(Charsets.UTF_8).size > 2048) return FALLBACK
        val parts = tokenize(values[0]) ?: return FALLBACK
        if (parts.isEmpty() || parts[0].lowercase(Locale.ROOT) !in setOf("attachment", "inline")) return FALLBACK
        val params = mutableMapOf<String, String>()
        for (part in parts.drop(1)) {
            val eq = part.indexOf('=')
            if (eq <= 0) return FALLBACK
            val key = part.substring(0, eq).trim().lowercase(Locale.ROOT)
            val value = part.substring(eq + 1).trim()
            if (!TOKEN.matches(key) || unquote(value) == null || params.put(key, value) != null) return FALLBACK
        }
        val name = if (params.containsKey("filename*")) decodeExtended(params.getValue("filename*"))
                   else params["filename"]?.let(::unquote)
        return if (name != null && safe(name)) name else FALLBACK
    }

    private fun tokenize(value: String): List<String>? {
        if (value.any { it.code < 32 && it != '\t' || it.code == 127 }) return null
        val out = mutableListOf<String>(); val part = StringBuilder(); var quoted = false; var escape = false
        for (c in value) {
            if (escape) { part.append(c); escape = false; continue }
            if (quoted && c == '\\') { part.append(c); escape = true; continue }
            if (c == '"') quoted = !quoted
            if (c == ';' && !quoted) { out.add(part.toString().trim()); part.setLength(0) } else part.append(c)
        }
        if (quoted || escape) return null
        out.add(part.toString().trim())
        return out
    }

    private fun unquote(value: String): String? {
        if (!value.startsWith('"')) return value.takeIf { TOKEN.matches(it) }
        if (value.length < 2 || !value.endsWith('"')) return null
        val result = StringBuilder(); var escaped = false
        for (c in value.substring(1, value.length - 1)) {
            if (escaped) { result.append(c); escaped = false }
            else if (c == '\\') escaped = true
            else if (c == '"') return null
            else result.append(c)
        }
        return if (escaped) null else result.toString()
    }

    private fun decodeExtended(value: String): String? {
        val match = EXTENDED.matchEntire(value) ?: return null
        val raw = match.groupValues[1]; val bytes = ByteArrayOutputStream(); var i = 0
        while (i < raw.length) {
            val c = raw[i]
            if (c == '%') {
                if (i + 2 >= raw.length) return null
                val hex = raw.substring(i + 1, i + 3)
                if (!Regex("[0-9a-fA-F]{2}").matches(hex)) return null
                val n = hex.toInt(16)
                bytes.write(n); i += 3
            } else {
                if (!ATTR.matches(c.toString())) return null
                bytes.write(c.code); i++
            }
        }
        return runCatching { StandardCharsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes.toByteArray())).toString() }.getOrNull()
    }

    private fun safe(name: String): Boolean = name.isNotBlank() && name != "." && name != ".." &&
        name.toByteArray(Charsets.UTF_8).size <= 255 && !Regex("^[A-Za-z]:").containsMatchIn(name) &&
        !name.first().isWhitespace() && !Character.isSpaceChar(name.first()) &&
        !name.last().isWhitespace() && !Character.isSpaceChar(name.last()) &&
        name.none { it == '/' || it == '\\' || it.isISOControl() || it == '\u061c' || it == '\u200e' ||
            it == '\u200f' || it in '\u202a'..'\u202e' || it in '\u2066'..'\u2069' }

    private const val FALLBACK = "download"
    private val TOKEN = Regex("[!#$%&'*+.^_`|~0-9A-Za-z-]+")
    private val ATTR = Regex("[!#$&+.^_`|~0-9A-Za-z-]")
    private val EXTENDED = Regex("(?i:utf-8)'[A-Za-z0-9-]*'(.*)")
}
