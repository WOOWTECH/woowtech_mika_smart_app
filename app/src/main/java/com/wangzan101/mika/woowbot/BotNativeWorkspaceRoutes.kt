package com.wangzan101.mika.woowbot

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets
import java.util.Locale

/** Candidate core.v1.2 policy only: not a renderer, capability negotiation or an HTTP client. */
internal object BotNativeWorkspaceRoutes {
    const val POLICY = "woow.native-workspace.core.v1.2"
    private const val ID = "[A-Za-z0-9_-]{1,128}"
    private val uploadId = Regex("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
    private val identifier = Regex(ID)
    private val mimeType = Regex("([A-Za-z0-9.+-]+/[A-Za-z0-9.+-]+)(?:[ \\t]*;[ \\t]*charset[ \\t]*=[ \\t]*utf-8)?", RegexOption.IGNORE_CASE)
    private val uploadTypes = setOf("text/csv", "text/plain", "application/pdf", "application/octet-stream", "image/png",
        "image/jpeg", "image/webp", "audio/wav", "audio/x-wav", "audio/mpeg", "audio/mp4", "audio/ogg", "audio/flac", "video/mp4")

    private enum class Body { NONE, JSON, UPLOAD }
    private data class Rule(val op: String, val method: String, val path: Regex,
        val query: Map<String, (String) -> Boolean> = emptyMap(), val required: Set<String> = emptySet(), val body: Body = Body.NONE)

    private fun number(min: Int, max: Int): (String) -> Boolean = { value ->
        value.length <= 9 && value.matches(Regex("0|[1-9][0-9]*")) && value.toIntOrNull()?.let { it in min..max } == true
    }
    private fun utf8(min: Int, max: Int): (String) -> Boolean = { value -> value.toByteArray(Charsets.UTF_8).size in min..max }
    private val rules = listOf(
        Rule("request", "GET", Regex("/api/auth/session")),
        Rule("request", "GET", Regex("/api/(health|edition|brand|team-map|notifications|inbox|inbox/count)")),
        Rule("request", "GET", Regex("/api/bots(/$ID)?"), mapOf("messages" to number(0, 500))),
        Rule("request", "GET", Regex("/api/threads/$ID/messages"), mapOf("limit" to number(1, 500), "before" to { identifier.matches(it) })),
        Rule("request", "GET", Regex("/api/search"), mapOf("q" to utf8(1, 512), "limit" to number(1, 100))),
        Rule("request", "POST", Regex("/api/bots/$ID/messages"), body = Body.JSON),
        Rule("request", "POST", Regex("/api/bots/$ID/(read|interrupt)"), body = Body.JSON),
        Rule("request", "POST", Regex("/api/(notifications/read-all|notifications/$ID/read|inbox/read-all|inbox/$ID/(read|done))"), body = Body.JSON),
        Rule("events.open", "GET", Regex("/api/events"), mapOf("screens" to { it == "off" }, "frames" to { it == "thread" },
            "window" to { it == "1" }), setOf("screens", "frames")),
        Rule("upload.open", "POST", Regex("/api/files"), mapOf("name" to { utf8(1, 255)(it) && it != "." && it != ".." && '/' !in it && '\\' !in it },
            "uploadId" to { uploadId.matches(it) }), setOf("name", "uploadId"), Body.UPLOAD),
        Rule("download.open", "POST", Regex("/api/threads/$ID/messages/$ID/file"), body = Body.JSON),
        Rule("logout", "POST", Regex("/api/auth/logout"), body = Body.JSON),
    )

    /** The caller must independently verify the profile binding and enforce all other bridge limits. */
    fun allows(verifiedPolicy: String?, op: String, method: String, target: String, contentType: String?): Boolean {
        if (verifiedPolicy != POLICY) return false
        if (target.length > 4096 || '#' in target || '\\' in target || target.count { it == '?' } > 1 ||
            target.any { it.code !in 0x21..0x7e }) return false
        val path = target.substringBefore('?')
        val rawQuery = target.substringAfter('?', "")
        if (!path.startsWith("/api/") || path.any { it.code !in 0x21..0x7e || it == '%' } ||
            path.split('/').any { it == "." || it == ".." } || rawQuery.toByteArray(Charsets.UTF_8).size > 2048) return false
        if ('?' in target && rawQuery.isEmpty()) return false
        val query = parseQuery(rawQuery) ?: return false
        val rule = rules.firstOrNull { it.op == op && it.method == method && it.path.matches(path) } ?: return false
        if (!query.keys.containsAll(rule.required) || query.any { (key, value) -> rule.query[key]?.invoke(value) != true }) return false
        return when (rule.body) {
            Body.NONE -> contentType == null
            Body.JSON -> contentType != null && mimeType.matchEntire(contentType)?.groupValues?.get(1)?.lowercase(Locale.ROOT) == "application/json"
            Body.UPLOAD -> contentType != null && mimeType.matchEntire(contentType)?.groupValues?.get(1)?.lowercase(Locale.ROOT) in uploadTypes
        }
    }

    private fun parseQuery(raw: String): Map<String, String>? {
        if (raw.isEmpty()) return emptyMap()
        val values = mutableMapOf<String, String>()
        for (part in raw.split('&')) {
            if (part.isEmpty() || '=' !in part) return null
            val key = decode(part.substringBefore('=')) ?: return null
            val value = decode(part.substringAfter('=')) ?: return null
            if (key.isEmpty() || values.put(key, value) != null) return null
        }
        return values
    }

    /** Exactly one form-style percent decode, with strict UTF-8 and no control characters. */
    private fun decode(value: String): String? {
        val bytes = ByteArrayOutputStream()
        var index = 0
        while (index < value.length) {
            val ch = value[index]
            when {
                ch == '%' -> {
                    if (index + 2 >= value.length) return null
                    if (value.substring(index + 1, index + 3).any { it !in '0'..'9' && it !in 'a'..'f' && it !in 'A'..'F' }) return null
                    val decoded = value.substring(index + 1, index + 3).toIntOrNull(16) ?: return null
                    bytes.write(decoded); index += 3
                }
                ch == '+' -> { bytes.write(' '.code); index++ }
                ch.code in 0x21..0x7e -> { bytes.write(ch.code); index++ }
                else -> return null
            }
        }
        val decoded = runCatching { StandardCharsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes.toByteArray())).toString() }.getOrNull() ?: return null
        return decoded.takeIf { result -> result.none { it.isISOControl() } }
    }
}
