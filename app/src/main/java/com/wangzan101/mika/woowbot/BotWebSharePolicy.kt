package com.wangzan101.mika.woowbot

import java.net.URI
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction

/** Conservative shared native limits. canShare can inspect metadata, not file contents or OS targets. */
internal object BotWebSharePolicy {
    const val MAX_FILES = 4
    const val MAX_FILE_BYTES = 2 * 1024 * 1024
    const val MAX_TOTAL_BYTES = 4 * 1024 * 1024
    const val CHUNK_BYTES = 32 * 1024
    const val MAX_WIRE_CHARS = 48 * 1024
    const val REQUEST_MS = 60_000L
    const val LEASE_MS = 120_000L
    val extensions = mapOf("image/png" to setOf("png"), "image/jpeg" to setOf("jpg", "jpeg"),
        "application/pdf" to setOf("pdf"), "text/plain" to setOf("txt"), "text/csv" to setOf("csv"))
    data class File(val name: String, val type: String, val size: Int)
    data class Payload(val title: String? = null, val text: String? = null, val url: String? = null,
                       val files: List<File> = emptyList()) {
        fun sendText() = listOfNotNull(text?.takeIf { it.isNotEmpty() }, url).joinToString("\n")
            .ifEmpty { title.orEmpty() }
    }
    fun safeText(s: String, bytes: Int): Boolean = s.length <= bytes && s.toByteArray(Charsets.UTF_8).size <= bytes &&
        s.none { (it.isISOControl() && it != '\n' && it != '\t') || it in '\u202a'..'\u202e' ||
            it in '\u2066'..'\u2069' || it == '\u200e' || it == '\u200f' || it == '\u061c' } &&
        runCatching { Charsets.UTF_8.newEncoder().canEncode(s) }.getOrDefault(false)
    fun valid(p: Payload): Boolean {
        if (p.title?.let { !safeText(it, 1024) } == true || p.text?.let { !safeText(it, 8192) } == true) return false
        if (p.url != null && !validUrl(p.url)) return false
        if (p.title.isNullOrEmpty() && p.text.isNullOrEmpty() && p.url == null && p.files.isEmpty()) return false
        return p.files.size <= MAX_FILES && p.files.all { f ->
            f.size in 1..MAX_FILE_BYTES && safeText(f.name, 128) && f.name.isNotBlank() &&
                f.name == f.name.trim() && !f.name.startsWith('.') &&
                f.name.none { it == '/' || it == '\\' || it == ':' || it.isISOControl() } &&
                f.name.substringAfterLast('.', "").lowercase(java.util.Locale.ROOT) in extensions[f.type].orEmpty()
        } && p.files.sumOf { it.size.toLong() } <= MAX_TOTAL_BYTES
    }
    fun validUrl(url: String): Boolean = safeText(url, 2048) &&
        url.none { it.isWhitespace() || it.isISOControl() || it == '\\' } && runCatching {
            val uri = URI(url)
            uri.scheme.equals("https", true) && !uri.host.isNullOrEmpty() && uri.rawUserInfo == null &&
                (uri.port == -1 || uri.port in 1..65535)
        }.getOrDefault(false)
    /** Signature/type consistency only: PDF/JPEG/PNG are not decoded or asserted harmless. */
    fun validContent(type: String, bytes: ByteArray): Boolean = when (type) {
        "image/png" -> bytes.size >= 8 && bytes.copyOfRange(0, 8).contentEquals(byteArrayOf(-119, 80, 78, 71, 13, 10, 26, 10))
        "image/jpeg" -> bytes.size >= 3 && bytes[0] == (-1).toByte() && bytes[1] == 0xd8.toByte() && bytes[2] == (-1).toByte()
        "application/pdf" -> bytes.size >= 5 && bytes.copyOfRange(0, 5).contentEquals("%PDF-".toByteArray())
        "text/plain", "text/csv" -> runCatching {
            val text = Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes))
            text.none { it == '\u0000' }
        }.getOrDefault(false)
        else -> false
    }
}
