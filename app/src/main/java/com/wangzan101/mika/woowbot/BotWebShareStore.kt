package com.wangzan101.mika.woowbot

import java.io.FileNotFoundException
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.StandardOpenOption
import java.util.UUID

/** Process-local leases. Construct once per process, off the UI thread; restart retires ALL old files.
 * Synchronized: expiry/read/upload/cancel have one ordering. Published leases outlive their WebView.
 */
internal class BotWebShareStore(private val root: Path, private val now: () -> Long,
                               private val retired: (String) -> Unit = {},
                               private val deletePath: (Path) -> Unit = { Files.deleteIfExists(it); Unit }) {
    private data class Entry(val payload: BotWebSharePolicy.Payload, val dir: Path, val started: Long,
                             var deadline: Long, val counts: IntArray, var sealed: Boolean = false,
                             var published: Boolean = false, var retired: Boolean = false)
    data class Metadata(val name: String, val type: String, val size: Int)
    private val entries = linkedMapOf<String, Entry>()
    init {
        Files.createDirectories(root)
        require(Files.isDirectory(root, NOFOLLOW_LINKS))
        Files.newDirectoryStream(root).use { paths -> paths.forEach(::deleteTree) }
    }
    @Synchronized fun begin(payload: BotWebSharePolicy.Payload): String {
        sweep()
        require(BotWebSharePolicy.valid(payload))
        require(entries.size < MAX_SESSIONS && reservedBytes() + payload.files.sumOf { it.size.toLong() } <= MAX_RESERVED)
        val id = UUID.randomUUID().toString()
        val dir = Files.createDirectory(root.resolve(id))
        try {
            payload.files.indices.forEach { Files.createFile(dir.resolve(it.toString())) }
            val time = now()
            entries[id] = Entry(payload.copy(files = payload.files.toList()), dir, time,
                Math.addExact(time, BotWebSharePolicy.REQUEST_MS), IntArray(payload.files.size))
        } catch (e: Exception) { deleteTree(dir); throw e }
        return id
    }
    @Synchronized fun append(id: String, index: Int, offset: Int, bytes: ByteArray) {
        val e = live(id)
        require(!e.sealed && !e.published && index in e.counts.indices &&
            bytes.size in 1..BotWebSharePolicy.CHUNK_BYTES && offset == e.counts[index] &&
            offset.toLong() + bytes.size <= e.payload.files[index].size)
        Files.newOutputStream(e.dir.resolve(index.toString()), StandardOpenOption.WRITE, StandardOpenOption.APPEND, NOFOLLOW_LINKS)
            .use { it.write(bytes) }
        e.counts[index] += bytes.size
    }
    @Synchronized fun seal(id: String) {
        val e = live(id)
        require(!e.sealed && !e.published)
        e.payload.files.forEachIndexed { i, f ->
            require(e.counts[i] == f.size)
            val bytes = Files.readAllBytes(e.dir.resolve(i.toString()))
            try { require(bytes.size == f.size && BotWebSharePolicy.validContent(f.type, bytes)) }
            finally { bytes.fill(0) }
        }
        e.sealed = true
    }
    /** Call after native consent. If launching fails, discard this lease. */
    @Synchronized fun publish(id: String) {
        val e = live(id)
        require(e.sealed && !e.published)
        e.published = true
        e.deadline = Math.addExact(now(), BotWebSharePolicy.LEASE_MS)
    }
    @Synchronized fun metadata(id: String, index: Int): Metadata {
        val e = published(id)
        val f = e.payload.files.getOrNull(index) ?: throw FileNotFoundException()
        return Metadata(f.name, f.type, f.size)
    }
    /** Called for each proxy-FD read; an already opened descriptor cannot bypass the deadline. */
    @Synchronized fun read(id: String, index: Int, offset: Long, count: Int, data: ByteArray): Int {
        val meta = metadata(id, index)
        require(offset >= 0 && count >= 0 && count <= data.size)
        if (offset >= meta.size) return 0
        val e = published(id)
        val amount = minOf(count.toLong(), meta.size - offset).toInt()
        Files.newByteChannel(e.dir.resolve(index.toString()), StandardOpenOption.READ, NOFOLLOW_LINKS).use { channel ->
            channel.position(offset)
            return channel.read(java.nio.ByteBuffer.wrap(data, 0, amount)).coerceAtLeast(0)
        }
    }
    @Synchronized fun discard(id: String) { entries[id]?.let { remove(id, it) } }
    @Synchronized fun sweep() {
        val time = now()
        // Retry every retired entry independently; one filesystem error must not stop other expiry.
        var failure: Exception? = null
        entries.toMap().forEach { (id, e) ->
            if (e.retired || time < e.started || time >= e.deadline) {
                try { remove(id, e) } catch (error: Exception) { failure = error }
            }
        }
        failure?.let { throw it }
    }
    @Synchronized fun reservedBytes(): Long = entries.values.sumOf { it.payload.files.sumOf { f -> f.size.toLong() } }
    @Synchronized fun count(): Int = entries.size
    private fun live(id: String): Entry {
        val e = entries[id] ?: throw FileNotFoundException()
        if (e.retired) throw FileNotFoundException()
        val time = now()
        if (time < e.started || time >= e.deadline) { remove(id, e); throw FileNotFoundException() }
        return e
    }
    private fun published(id: String) = live(id).also { if (!it.published) throw FileNotFoundException() }
    private fun remove(id: String, e: Entry) {
        // Retire capability BEFORE any fallible revoke/deletion. It cannot be republished/reopened.
        e.retired = true
        e.published = false
        retired(id) // reader permits/grants retire even if physical deletion must be retried
        // Keep accounting until deletion succeeds, so cleanup failure cannot release quota falsely.
        deleteTree(e.dir)
        entries.remove(id)
    }
    private fun deleteTree(path: Path) {
        if (Files.isDirectory(path, NOFOLLOW_LINKS)) Files.newDirectoryStream(path).use { it.forEach(::deleteTree) }
        deletePath(path)
    }
    companion object {
        const val MAX_RESERVED = 8L * 1024 * 1024
        const val MAX_SESSIONS = 8
    }
}
