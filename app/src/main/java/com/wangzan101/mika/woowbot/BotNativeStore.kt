package com.wangzan101.mika.woowbot

import android.content.Context
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.util.AtomicFile
import com.wangzan101.mika.settings.KeystoreKeyCipher
import java.io.File
import java.io.IOException
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.UUID
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.int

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

internal interface BotNativeStoreFileIo {
    fun open(file: File): FileOutputStream
    fun sync(output: FileOutputStream)
    fun move(source: File, target: File)
    fun syncDirectory(directory: File)
}
internal object BotNativeStoreSystemFileIo : BotNativeStoreFileIo {
    override fun open(file: File) = FileOutputStream(file)
    override fun sync(output: FileOutputStream) = output.fd.sync()
    override fun move(source: File, target: File) {
        Files.move(source.toPath(), target.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
    }
    override fun syncDirectory(directory: File) {
        try {
            val fd = Os.open(directory.path, OsConstants.O_RDONLY, 0)
            try {
                if (!OsConstants.S_ISDIR(Os.fstat(fd).st_mode)) throw IOException("native store parent is not a directory")
                Os.fsync(fd)
            } finally { Os.close(fd) }
        } catch (e: ErrnoException) { throw IOException("native store directory sync failed", e) }
    }
}

/** No credentials or service metadata are backed up; a keystore key protects the complete file. */
internal class BotNativeStore(context: Context, private val io: BotNativeStoreFileIo = BotNativeStoreSystemFileIo) {
    private val file = AtomicFile(File(context.noBackupFilesDir, "woowbot-native-connections.enc"))
    private val lockFile = File(context.noBackupFilesDir, "woowbot-native-connections.lock")
    private val cipher = KeystoreKeyCipher("mika-woowbot-native-pairings-v1")
    private val json = Json { ignoreUnknownKeys = true }

    // Never remove or replace the lock file: cooperating processes must lock the same inode.
    private fun <T> transaction(action: () -> T): T = synchronized(lock) {
        RandomAccessFile(lockFile, "rw").use { handle -> handle.channel.lock().use { action() } }
    }

    private fun read(): List<BotNativeConnection> {
        // AtomicFile.openRead deletes .new when a base exists. Its commit status is unknowable.
        if (File(file.baseFile.path + ".new").exists()) throw IOException("uncommitted legacy native store requires recovery")
        // A crash may have left the only copy of a just-redeemed credential in staging.
        // Do not promote, truncate, or delete it without knowing whether the rename occurred.
        if (File(file.baseFile.path + ".staging").exists()) throw IOException("uncommitted native store staging requires recovery")
        val backup = File(file.baseFile.path + ".bak")
        if (!file.baseFile.exists() && !backup.exists()) return emptyList()
        val bytes = file.openRead().use {
            if (backup.exists()) throw IOException("legacy connection backup restore not confirmed")
            require(file.baseFile.length() <= MAX_FILE_BYTES)
            it.readBytes()
        }
        val plain = cipher.decrypt(bytes).toString(Charsets.UTF_8)
        val parsed = json.parseToJsonElement(plain) as JsonArray
        val entries = if (parsed.firstOrNull() is JsonArray) decodeCompact(parsed) else json.decodeFromString<List<BotNativeConnection>>(plain)
        return entries.also {
            require(it.size <= 20 && it.map { entry -> entry.id }.distinct().size == it.size)
            it.forEach { entry -> require(BotOrigin.parse(entry.origin).value == entry.origin && entry.token.isNotBlank()) }
        }
    }
    // Compact form is selected only when the legacy object encoding exceeds the hard limit.
    // Positional records have six elements; bit flags make verify/retire size invariant.
    private fun compact(entries: List<BotNativeConnection>) = JsonArray(entries.map { e -> JsonArray(listOf(
        JsonPrimitive(e.id), JsonPrimitive(e.origin), JsonPrimitive(e.token), JsonPrimitive(e.session),
        e.environmentId?.let(::JsonPrimitive) ?: JsonNull,
        JsonPrimitive((if (e.retired) 1 else 0) or (if (e.verified) 2 else 0) or (if (e.environmentFromPairing) 4 else 0))
    )) }).toString().toByteArray(Charsets.UTF_8)
    private fun decodeCompact(rows: JsonArray): List<BotNativeConnection> = rows.map { row ->
        val a = row as JsonArray
        require(a.size == 6)
        fun string(index: Int): String = (a[index] as JsonPrimitive).let { require(it.isString); it.content }
        val flags = (a[5] as JsonPrimitive).int.also { require(it in 0..7) }
        BotNativeConnection(string(0), string(1), string(2), string(3),
            if (a[4] is JsonNull) null else string(4), flags and 1 != 0, flags and 2 != 0, flags and 4 != 0)
    }

    // Pending credentials remain available to existing push/revocation code.
    fun all(): List<BotNativeConnection> = transaction { read().filterNot { it.retired } }
    fun visible(): List<BotNativeConnection> = transaction { read().filter { !it.retired && it.verified } }
    fun pending(): List<BotNativeConnection> = transaction { read().filter { !it.retired && !it.verified } }
    fun retired(): List<BotNativeConnection> = transaction { read().filter { it.retired } }

    fun add(origin: String, session: BotPairingSession, verified: Boolean = true): BotNativeConnection = transaction {
        addLocked(read(), origin, session, verified)
    }
    /** Reserve the count and worst-case exchange space while holding the same process lock through redemption. */
    fun redeemAndAdd(origin: String, redeem: () -> BotPairingSession): BotNativeConnection = transaction {
        val entries = read()
        require(entries.size < 20) { "native connection count limit" }
        val canonical = BotOrigin.parse(origin).value
        // Actual AES-GCM expansion is 28 bytes; leave extra room for lifecycle and discovery fields.
        val existing = compact(entries).size.toLong() + CIPHER_OVERHEAD + LIFECYCLE_RESERVE * (entries.size + 1L)
        if (existing + PAIRING_RESERVE > MAX_FILE_BYTES) throw IOException("insufficient native pairing capacity")
        // Probe known unsupported directory-sync implementations before consuming a code.
        // This cannot predict failures in the subsequent exchange or actual commit.
        io.syncDirectory(file.baseFile.parentFile!!)
        val session = redeem()
        addLocked(entries, canonical, session, false, PAIRING_RESERVE)
    }
    private fun addLocked(entries: List<BotNativeConnection>, origin: String, session: BotPairingSession,
                          verified: Boolean, maximumAddition: Int? = null): BotNativeConnection {
        require(entries.size < 20)
        val canonicalOrigin = BotOrigin.parse(origin).value
        session.requireOrigin(canonicalOrigin)
        val environment = session.pairedEnvironment(canonicalOrigin)
        val entry = BotNativeConnection(UUID.randomUUID().toString(), canonicalOrigin, session.token, session.sessionJson,
            environmentId = environment, verified = verified, environmentFromPairing = environment != null)
        if (maximumAddition != null && compact(entries + entry).size.toLong() - compact(entries).size > maximumAddition)
            throw IOException("pairing response exceeds reserved capacity")
        write(entries + entry)
        return entry
    }
    /** Promote only the same still-pending credential after a successful native API response. */
    fun verify(captured: BotNativeConnection): BotNativeConnection? = transaction {
        val entries = read()
        val found = entries.firstOrNull { it == captured && !it.retired && !it.verified } ?: return@transaction null
        val updated = found.copy(verified = true)
        write(entries.map { if (it.id == found.id) updated else it })
        updated
    }
    /** Push discovery can pin a legacy environment, but cannot establish pairing provenance. */
    fun pinEnvironment(captured: BotNativeConnection, environment: String): BotNativeConnection? = transaction {
        // Match the already enforced push credential contract and the reserved worst case.
        require(environment.length in 1..512 && environment.all { it.code in 33..126 })
        val entries = read()
        val found = entries.firstOrNull { it == captured && !it.retired } ?: return@transaction null
        if (found.environmentId != null) return@transaction found.takeIf { it.environmentId == environment }
        val updated = found.copy(environmentId = environment, environmentFromPairing = false)
        write(entries.map { if (it.id == found.id) updated else it })
        updated
    }
    /** Keep retired credentials only for logout retry. */
    fun retire(id: String): BotNativeConnection? = transaction {
        val entries = read()
        val found = entries.firstOrNull { it.id == id } ?: return@transaction null
        val retired = found.copy(retired = true)
        if (!found.retired) write(entries.map { if (it.id == id) retired else it })
        retired
    }
    fun forgetRetired(id: String) = transaction {
        val entries = read()
        write(entries.filterNot { it.id == id && it.retired })
    }
    private fun write(entries: List<BotNativeConnection>) {
        var bytes = cipher.encrypt(json.encodeToString(entries).toByteArray(Charsets.UTF_8))
        if (bytes.size > MAX_FILE_BYTES) bytes = cipher.encrypt(compact(entries))
        if (bytes.size > MAX_FILE_BYTES) throw IOException("native connection store exceeds limit")
        val staging = File(file.baseFile.parentFile, file.baseFile.name + ".staging")
        try {
            io.open(staging).use { output -> output.write(bytes); io.sync(output) }
            io.move(staging, file.baseFile)
            // Failure here is ambiguous: rename may already be visible, so never claim rollback.
            io.syncDirectory(file.baseFile.parentFile!!)
        } finally {
            if (staging.exists()) staging.delete()
        }
        // Readback detects silent replacement failure; it is not proof of crash durability.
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
        private const val CIPHER_OVERHEAD = 28
        private const val LIFECYCLE_RESERVE = 2048
        private const val PAIRING_RESERVE = 192 * 1024
        private val lock = Any()
    }
}
