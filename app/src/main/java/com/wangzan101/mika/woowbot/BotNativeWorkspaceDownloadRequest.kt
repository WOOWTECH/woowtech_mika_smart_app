package com.wangzan101.mika.woowbot

import java.nio.CharBuffer
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** Candidate request preparation; the server still authorizes the reference against the stored message. */
internal object BotNativeWorkspaceDownloadRequest {
    class Prepared(val target: String, val body: ByteArray) {
        override fun toString() = "Prepared(target=[redacted], body=[redacted])"
    }

    fun prepare(policy: String?, threadId: String, messageId: String, reference: String, entryPresent: Boolean): Prepared {
        if (entryPresent) throw BotNativeWorkspaceHttp.Failure("UNSUPPORTED_OPERATION")
        val target = "/api/threads/$threadId/messages/$messageId/file"
        if (!BotNativeWorkspaceRoutes.allows(policy, "download.open", "POST", target, "application/json"))
            throw BotNativeWorkspaceHttp.Failure("FORBIDDEN_ROUTE")
        val length = runCatching { StandardCharsets.UTF_8.newEncoder().onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT).encode(CharBuffer.wrap(reference)).remaining() }.getOrNull()
        if (reference.isEmpty() || length == null || length > 2048 || reference.any { it.code < 32 || it.code == 127 } ||
            URL_PREFIX.containsMatchIn(reference)) throw BotNativeWorkspaceHttp.Failure("INVALID_REQUEST")
        val body = buildJsonObject { put("path", reference) }.toString().toByteArray(Charsets.UTF_8)
        return Prepared(target, body)
    }

    private val URL_PREFIX = Regex("^https?:", RegexOption.IGNORE_CASE)
}
