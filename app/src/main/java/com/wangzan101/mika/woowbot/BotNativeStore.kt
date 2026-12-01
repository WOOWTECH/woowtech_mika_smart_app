package com.wangzan101.mika.woowbot

import android.content.Context
import android.util.AtomicFile
import com.wangzan101.mika.settings.KeystoreKeyCipher
import java.io.File
import java.io.IOException
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.UUID
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

@Serializable
internal data class BotNativeConnection(
    val id: String,
    val origin: String,
    val token: String,
    val session: String,
    val environmentId: String? = null,
    val retired: Boolean = false,
    val verified: Boolean = false,
    val environmentFromPairing: Boolean = false,
) {
    override fun toString(): String = "BotNativeConnection(id=$id, origin=$origin, token=[redacted], session=[redacted])"
}

/** Checked file operations; the staging file is in the same no-backup directory as the target. */
internal interface BotNativeStoreFileIo {
    fun open(file: File): FileOutputStream
    fun sync(output: FileOutputStream)
    fun move(source: File, target: File)
}
internal object BotNativeStoreSystemFileIo : BotNativeStoreFileIo {
    override fun open(file: File) = FileOutputStream(file)
    override fun sync(output: FileOutputStream) = output.fd.sync()
    override fun move(source: File, target: File) {
        Files.move(source.toPath(), target.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
    }
}

/** No credentials or service metadata are backed up; a keystore key protects the complete file. */
internal class BotNativeStore(context: Context, private val io: BotNativeStoreFileIo = BotNativeStoreSystemFileIo) {
    private val file = AtomicFile(File(context.noBackupFilesDir, "woowbot-native-connections.enc"))
    private val cipher = KeystoreKeyCipher("mika-woowbot-native-pairings-v1")
    private val json = Json { ignoreUnknownKeys = true }

    private fun read(): List<BotNativeConnection> {
        // AtomicFile may need to restore a legacy .bak before the base exists.
        val backup = File(file.baseFile.path + ".bak")
        if (!file.baseFile.exists() && !backup.exists()) return emptyList()
        val bytes = file.openRead().use {
            if (backup.exists()) throw IOException("legacy connection backup restore not confirmed")
            require(file.baseFile.length() <= MAX_FILE_BYTES)
            it.readBytes()
        }
        return json.decodeFromString<List<BotNativeConnection>>(cipher.decrypt(bytes).toString(Charsets.UTF_8)).also { entries ->
            require(entries.size <= 20 && entries.map { it.id }.distinct().size == entries.size)
            entries.forEach { require(BotOrigin.parse(it.origin).value == it.origin && it.token.isNotBlank()) }
        }
    }

    // Keep all active credentials available to existing push/revocation code while the UI
    // independently gates unverified entries. Never interpret offline migration as logout.
    fun all(): List<BotNativeConnection> = synchronized(lock) { read().filterNot { it.retired } }
    fun visible(): List<BotNativeConnection> = synchronized(lock) { read().filter { !it.retired && it.verified } }
    fun pending(): List<BotNativeConnection> = synchronized(lock) { read().filter { !it.retired && !it.verified } }
    fun retired(): List<BotNativeConnection> = synchronized(lock) { read().filter { it.retired } }

    fun add(origin: String, session: BotPairingSession, verified: Boolean = true): BotNativeConnection = synchronized(lock) {
        val entries = read()
        require(entries.size < 20)
        val canonicalOrigin = BotOrigin.parse(origin).value
        session.requireOrigin(canonicalOrigin)
        val environment = session.pairedEnvironment(canonicalOrigin)
        val entry = BotNativeConnection(UUID.randomUUID().toString(), canonicalOrigin, session.token, session.sessionJson,
            environmentId = environment, verified = verified, environmentFromPairing = environment != null)
        write(entries + entry)
        entry
    }

    /** Promote only the same still-pending credential after a successful native API response. */
    fun verify(captured: BotNativeConnection): BotNativeConnection? = synchronized(lock) {
        val entries = read()
        val found = entries.firstOrNull { it == captured && !it.retired && !it.verified } ?: return@synchronized null
        val updated = found.copy(verified = true)
        write(entries.map { if (it.id == found.id) updated else it })
        updated
    }

    /** Discovery may pin a legacy environment for push, never pairing provenance. */
    fun pinEnvironment(captured: BotNativeConnection, environment: String): BotNativeConnection? = synchronized(lock) {
        val entries = read()
        val found = entries.firstOrNull { it == captured && !it.retired } ?: return@synchronized null
        if (found.environmentId != null) return@synchronized found.takeIf { it.environmentId == environment }
        val updated = found.copy(environmentId = environment, environmentFromPairing = false)
        write(entries.map { if (it.id == found.id) updated else it })
        updated
    }

    /** Retired records are invisible to the UI and cannot be registered; the token is retained only for logout retry. */
    fun retire(id: String): BotNativeConnection? = synchronized(lock) {
        val entries = read()
        val found = entries.firstOrNull { it.id == id } ?: return@synchronized null
        val retired = found.copy(retired = true)
        if (!found.retired) write(entries.map { if (it.id == id) retired else it })
        retired
    }
    fun forgetRetired(id: String) = synchronized(lock) {
        val entries = read()
        write(entries.filterNot { it.id == id && it.retired })
    }
    private fun write(entries: List<BotNativeConnection>) {
        val bytes = cipher.encrypt(json.encodeToString(entries).toByteArray(Charsets.UTF_8))
        // Bound the ciphertext, including IV and authentication tag, before touching the old file.
        if (bytes.size > MAX_FILE_BYTES) throw IOException("native connection store exceeds limit")
        val staging = File(file.baseFile.parentFile, file.baseFile.name + ".staging")
        try {
            // use() reports write, sync and close failures before the old file is replaced.
            io.open(staging).use { output -> output.write(bytes); io.sync(output) }
            // No non-atomic fallback: a provider unable to do this must fail closed.
            io.move(staging, file.baseFile)
        } finally {
            if (staging.exists()) staging.delete()
        }
        // Verify the exact committed bytes. This cannot prove persistence across later I/O or power loss.
        val matches = try { file.openRead().use { input ->
            val buffer = ByteArray(8192)
            var offset = 0
            while (offset < bytes.size) {
                val count = input.read(buffer, 0, minOf(buffer.size, bytes.size - offset))
                if (count <= 0) break
                for (i in 0 until count) if (buffer[i] != bytes[offset + i]) return@use false
                offset += count
            }
            offset == bytes.size && input.read() == -1
        } } catch (_: IOException) { false }
        if (!matches) throw IOException("native connection store commit not confirmed")
    }
    companion object {
        private const val MAX_FILE_BYTES = 512 * 1024
        private val lock = Any()
    }
}
