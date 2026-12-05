package com.wangzan101.mika.woowbot

import java.net.URI
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.nio.file.StandardOpenOption
import java.util.Locale

/**
 * Unwired, worker-thread-only experiment. The host must supply authenticated WebMessage metadata,
 * a current native document binding, and an explicit native confirmation click. This class does
 * not inject JavaScript, issue Android URI grants, launch a chooser, or schedule expiry.
 * All methods are serialized; do not call them on the UI thread (they may perform disk I/O).
 */
internal class BotWebShareCandidate(private val root: Path, private val clockMs: () -> Long) {
    data class Binding(val view: Any, val service: String, val profile: String, val origin: String, val generation: Long)
    data class Source(val view: Any, val origin: String, val mainFrame: Boolean)
    data class FileInput(val type: String, val bytes: ByteArray)
    data class Input(val title: String? = null, val text: String? = null, val url: String? = null,
                     val files: List<FileInput> = emptyList())
    class Ticket internal constructor()
    data class StagedFile(val type: String, val path: Path)
    data class Prepared(val title: String?, val text: String?, val url: String?, val files: List<StagedFile>, val expiresAt: Long)
    private class Pending(val ticket: Ticket, val binding: Binding, val title: String?, val text: String?, val url: String?,
                          val files: List<FileInput>, val offeredAt: Long, var directory: Path? = null, var prepared: Prepared? = null)
    private var pending: Pending? = null

    /** Source fields must be from the platform callback, not JavaScript. No file is staged yet. */
    @Synchronized fun offer(binding: Binding, current: Binding, source: Source, input: Input): Ticket? {
        if (pending != null || !same(binding, current) || source.view !== binding.view || !source.mainFrame) return null
        val origin = runCatching { BotOrigin.parse(source.origin).value }.getOrNull() ?: return null
        if (origin != binding.origin || runCatching { BotOrigin.parse(binding.origin).value }.getOrNull() != binding.origin) return null
        if (!validString(input.title, MAX_TITLE) || !validString(input.text, MAX_TEXT) || !validUrl(input.url)) return null
        if (input.title.isNullOrEmpty() && input.text.isNullOrEmpty() && input.url.isNullOrEmpty() && input.files.isEmpty()) return null
        if (input.files.size > MAX_FILES) return null
        val inputs = input.files.toList()
        if (inputs.size > MAX_FILES) return null
        var size = 0L
        for (file in inputs) {
            if (file.type !in TYPES || file.bytes.size !in 1..MAX_FILE_BYTES) return null
            size += file.bytes.size
            if (size > MAX_TOTAL_BYTES) return null
        }
        // Validate snapshots, not caller-owned mutable buffers.
        val files = inputs.map { FileInput(it.type, it.bytes.copyOf()) }
        if (files.any { !validContent(it.type, it.bytes) }) {
            files.forEach { it.bytes.fill(0) }
            return null
        }
        val ticket = Ticket()
        pending = Pending(ticket, binding, input.title, input.text, input.url, files, clockMs())
        return ticket
    }

    /**
     * Call only from a fresh, explicit native confirmation belonging to this ticket. A JavaScript
     * flag or a recent generic touch is not proof. The caller must recheck current native binding
     * and invoke invalidation on navigation, cancellation, service switch and destruction.
     */
    @Synchronized fun approveFromNativeConfirmation(ticket: Ticket, current: Binding): Prepared? {
        val item = pending ?: return null
        if (item.ticket !== ticket || item.prepared != null) return null
        if (!same(item.binding, current) || !alive(item.offeredAt, clockMs(), APPROVAL_MS)) { clear(); return null }
        var dir: Path? = null
        try {
            val files = if (item.files.isEmpty()) emptyList() else {
                require(Files.isDirectory(root, LinkOption.NOFOLLOW_LINKS))
                dir = Files.createTempDirectory(root, "web-share-")
                item.directory = dir
                item.files.mapIndexed { index, file ->
                    val path = dir!!.resolve("shared-${index + 1}.${TYPES.getValue(file.type)}")
                    Files.newOutputStream(path, StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE, LinkOption.NOFOLLOW_LINKS).use { it.write(file.bytes) }
                    StagedFile(file.type, path)
                }
            }
            val now = clockMs()
            if (!alive(item.offeredAt, now, APPROVAL_MS)) { clear(); return null }
            val result = Prepared(item.title, item.text, item.url, files, Math.addExact(now, LEASE_MS))
            item.prepared = result
            item.files.forEach { it.bytes.fill(0) }
            return result
        } catch (error: Exception) {
            clear()
            throw error
        }
    }

    /** A host must also schedule this at expiry; otherwise the deadline is not enforced in time. */
    @Synchronized fun expire() {
        val item = pending ?: return
        val now = clockMs()
        val prepared = item.prepared
        if (prepared == null && !alive(item.offeredAt, now, APPROVAL_MS) ||
            prepared != null && (now < item.offeredAt || now >= prepared.expiresAt)) clear()
    }
    @Synchronized fun cancel(ticket: Ticket) { if (pending?.ticket === ticket) clear() }
    @Synchronized fun invalidate() { clear() }

    private fun clear() {
        val item = pending ?: return
        // Keep ownership on cleanup failure so a later call can retry; never silently claim cleanup.
        item.files.forEach { it.bytes.fill(0) }
        item.directory?.let { directory ->
            if (Files.exists(directory, LinkOption.NOFOLLOW_LINKS)) {
                Files.newDirectoryStream(directory).use { entries -> entries.forEach { Files.deleteIfExists(it) } }
                Files.deleteIfExists(directory)
            }
            item.directory = null
        }
        pending = null
    }

    private fun same(a: Binding, b: Binding): Boolean = a.view === b.view && a.service == b.service &&
        a.profile == b.profile && a.origin == b.origin && a.generation == b.generation

    companion object {
        const val MAX_TITLE = 1024
        const val MAX_TEXT = 32768
        const val MAX_URL = 4096
        const val MAX_FILES = 4
        const val MAX_FILE_BYTES = 2 * 1024 * 1024
        const val MAX_TOTAL_BYTES = 4 * 1024 * 1024
        const val APPROVAL_MS = 30_000L
        const val LEASE_MS = 60_000L
        private val TYPES = mapOf("image/png" to "png", "image/jpeg" to "jpg", "application/pdf" to "pdf", "text/plain" to "txt")
        private fun alive(start: Long, now: Long, limit: Long) = start >= 0 && now >= start && now - start < limit
        private fun validString(value: String?, limit: Int) = value == null ||
            (value.length <= limit && value.toByteArray(Charsets.UTF_8).size <= limit && value.none { it == '\u0000' })
        private fun validUrl(value: String?): Boolean {
            if (value == null) return true
            if (value.isEmpty() || value.length > MAX_URL || value.toByteArray(Charsets.UTF_8).size > MAX_URL || value.any { it.isWhitespace() || it.isISOControl() || it == '\\' }) return false
            return runCatching {
                val uri = URI(value)
                uri.scheme?.lowercase(Locale.ROOT) in setOf("http", "https") && uri.host != null && uri.rawUserInfo == null &&
                    (uri.port == -1 || uri.port in 1..65535)
            }.getOrDefault(false)
        }
        private fun validContent(type: String, bytes: ByteArray): Boolean = when (type) {
            "image/png" -> bytes.size >= 8 && bytes.take(8) == listOf(-119, 80, 78, 71, 13, 10, 26, 10).map { it.toByte() }
            "image/jpeg" -> bytes.size >= 3 && bytes[0] == 0xff.toByte() && bytes[1] == 0xd8.toByte() && bytes[2] == 0xff.toByte()
            "application/pdf" -> bytes.size >= 5 && bytes.copyOfRange(0, 5).contentEquals("%PDF-".toByteArray())
            "text/plain" -> runCatching {
                val chars = Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes))
                chars.none { it == '\u0000' }
            }.getOrDefault(false)
            else -> false
        }
    }
}
