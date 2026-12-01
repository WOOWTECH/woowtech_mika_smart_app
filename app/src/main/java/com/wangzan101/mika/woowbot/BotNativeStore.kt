package com.wangzan101.mika.woowbot

import android.content.Context
import android.os.SystemClock
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.util.AtomicFile
import com.wangzan101.mika.settings.ensureKeystoreKey
import com.wangzan101.mika.settings.existingKeystoreKeyCipher
import java.io.File
import java.io.IOException
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.nio.file.LinkOption
import java.nio.file.attribute.BasicFileAttributes
import java.nio.channels.OverlappingFileLockException
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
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

/** No credential contents are included in these errors or their user-facing messages. */
internal class BotNativeStoreRecoveryRequired(@Suppress("UNUSED_PARAMETER") cause: Throwable? = null) : IOException("native store has an unconfirmed copy")
internal class BotNativeStoreOutcomeUnknown(@Suppress("UNUSED_PARAMETER") cause: Throwable? = null) : IOException("native store outcome is unknown")
internal class BotNativeStoreCapacityExceeded : IOException("native store capacity exceeded")

/** Opaque, short-lived evidence bound to the files reviewed before device authentication. */
internal data class BotNativeDuplicateStage(
    internal val baseKey: String, internal val stageKey: String,
    internal val baseModified: Long, internal val stageModified: Long,
    internal val baseDigest: String, internal val stageDigest: String,
) {
    override fun toString() = "BotNativeDuplicateStage([redacted])"
}

/** No credentials or service metadata are backed up; a keystore key protects the complete file. */
internal class BotNativeStore(context: Context, private val io: BotNativeStoreFileIo = BotNativeStoreSystemFileIo,
                              private val nowMillis: () -> Long = SystemClock::elapsedRealtime) {
    private val file = AtomicFile(File(context.noBackupFilesDir, "woowbot-native-connections.enc"))
    private val lockFile = File(context.noBackupFilesDir, "woowbot-native-connections.lock")
    private val cipher = existingKeystoreKeyCipher(KEY_ALIAS)
    private val json = Json { ignoreUnknownKeys = true }

    // Never remove or replace the lock file: cooperating processes must lock the same inode.
    private fun <T> transaction(action: () -> T): T {
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(LOCK_WAIT_MS)
        if (!lock.tryLock(LOCK_WAIT_MS, TimeUnit.MILLISECONDS)) throw IOException("native store busy")
        try {
            RandomAccessFile(lockFile, "rw").use { handle ->
                while (true) {
                    val held = try { handle.channel.tryLock() } catch (_: OverlappingFileLockException) { null }
                    if (held != null) return held.use { action() }
                    if (System.nanoTime() >= deadline) throw IOException("native store busy")
                    Thread.sleep(5)
                }
            }
        } finally { lock.unlock() }
    }

    // A separate stable lock linearizes recovery marker publication with a writer's final
    // check. It is never held while acquiring the store lock or writing the recovery body.
    private fun <T> publication(action: () -> T): T {
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(LOCK_WAIT_MS)
        if (!publicationLock.tryLock(LOCK_WAIT_MS, TimeUnit.MILLISECONDS)) throw IOException("native publication busy")
        try {
            RandomAccessFile(File(file.baseFile.parentFile, "woowbot-native-publication.lock"), "rw").use { handle ->
                while (true) {
                    val held = try { handle.channel.tryLock() } catch (_: OverlappingFileLockException) { null }
                    if (held != null) return held.use { action() }
                    if (System.nanoTime() >= deadline) throw IOException("native publication busy")
                    Thread.sleep(5)
                }
            }
        } finally { publicationLock.unlock() }
    }

    // Only called with the store lock. Never replace a lost key while any encrypted
    // base, side file, recovery copy, archived duplicate, or live reservation could exist.
    private fun prepareKey() {
        val children = file.baseFile.parentFile!!.listFiles() ?: throw IOException("native key evidence listing failed")
        val encryptedEvidence = children.any {
            it.name == file.baseFile.name || it.name.startsWith(file.baseFile.name + ".") ||
                it.name.startsWith(ARCHIVE_PREFIX) || it.name.startsWith(RESERVATION_PREFIX)
        }
        ensureKeystoreKey(KEY_ALIAS, createIfMissing = !encryptedEvidence)
        // Fail before exchanging a one-shot code if the existing key cannot perform both operations.
        check(cipher.decrypt(cipher.encrypt(ByteArray(0))).isEmpty())
    }

    private fun read(): List<BotNativeConnection> {
        // Unknown sibling artifacts may be another version or interrupted copy. Do not
        // infer that they are disposable or proceed to a write while they exist.
        val names = file.baseFile.parentFile!!.listFiles()?.map { it.name }
            ?: throw IOException("native store listing failed")
        if (hasUnknownSide(names)) throw BotNativeStoreRecoveryRequired()
        // AtomicFile.openRead deletes .new when a base exists. Its commit status is unknowable.
        if (File(file.baseFile.path + ".new").exists()) throw BotNativeStoreRecoveryRequired()
        // A crash may have left the only copy of a just-redeemed credential in staging.
        // Do not promote, truncate, or delete it without knowing whether the rename occurred.
        if (File(file.baseFile.path + ".staging").exists()) throw BotNativeStoreRecoveryRequired()
        ensureNoRecovery()
        val backup = File(file.baseFile.path + ".bak")
        // AtomicFile restores .bak over an existing base, destroying one of two copies.
        // Only the lone-backup case is unambiguous enough for legacy restoration.
        if (backup.exists() && file.baseFile.exists()) throw BotNativeStoreRecoveryRequired()
        if (!file.baseFile.exists() && !backup.exists()) return emptyList()
        val bytes = file.openRead().use {
            if (backup.exists()) throw IOException("legacy connection backup restore not confirmed")
            require(file.baseFile.length() <= MAX_FILE_BYTES)
            it.readBytes()
        }
        return decode(bytes)
    }
    private fun ensureNoRecovery() {
        val recovery = file.baseFile.parentFile!!.listFiles { _, name -> name.startsWith(file.baseFile.name + ".recovery-") }
            ?: throw IOException("native recovery listing failed")
        if (recovery.isNotEmpty()) throw BotNativeStoreRecoveryRequired()
    }
    private fun decode(bytes: ByteArray): List<BotNativeConnection> {
        return decodePlain(cipher.decrypt(bytes))
    }
    private fun decodePlain(bytes: ByteArray): List<BotNativeConnection> {
        val plain = bytes.toString(Charsets.UTF_8)
        val parsed = json.parseToJsonElement(plain) as JsonArray
        val entries = if (parsed.firstOrNull() is JsonArray) decodeCompact(parsed) else json.decodeFromString<List<BotNativeConnection>>(plain)
        return entries.also {
            require(it.size <= 20 && it.map { entry -> entry.id }.distinct().size == it.size)
            it.forEach { entry -> require(BotOrigin.parse(entry.origin).value == entry.origin && entry.token.isNotBlank()) }
        }
    }

    // A candidate is available only for exact authenticated plaintext duplicates, never for a
    // partial file, a different version of a record, or any other recovery artifact.
    private fun duplicateStage(): BotNativeDuplicateStage? {
        val base = file.baseFile
        val stage = File(base.path + ".staging")
        val dir = base.parentFile!!
        val children = dir.listFiles() ?: throw IOException("native recovery listing failed")
        if (hasUnknownSide(children.map { it.name })) return null
        if (children.any { it.name == base.name + ".new" || it.name == base.name + ".bak" ||
                    it.name.startsWith(base.name + ".recovery-") || it.name.startsWith(RESERVATION_PREFIX) }) return null
        if (children.count { it.name.startsWith(ARCHIVE_PREFIX) } >= MAX_ARCHIVES) return null
        fun attributes(target: File): BasicFileAttributes? = try {
            Files.readAttributes(target.toPath(), BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
        } catch (_: java.nio.file.NoSuchFileException) { null }
        val b = attributes(base) ?: return null
        val s = attributes(stage) ?: return null
        if (!b.isRegularFile || !s.isRegularFile || b.size() !in 1..MAX_FILE_BYTES.toLong() || b.size() != s.size()) return null
        val bk = b.fileKey()?.toString() ?: return null
        val sk = s.fileKey()?.toString() ?: return null
        fun bounded(target: File): ByteArray = target.inputStream().use { input ->
            val output = java.io.ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                if (n == 0) throw IOException("native recovery read failed")
                if (output.size() + n > MAX_FILE_BYTES) throw IOException("native recovery file too large")
                output.write(buffer, 0, n)
            }
            output.toByteArray()
        }
        val baseBytes = bounded(base)
        val stageBytes = bounded(stage)
        // Both GCM tags must verify. Compare raw plaintext bytes, not parsed fields:
        // unknown future fields and formatting must not be silently discarded.
        val basePlain = cipher.decrypt(baseBytes)
        val stagePlain = if (baseBytes.contentEquals(stageBytes)) basePlain else cipher.decrypt(stageBytes)
        if (!basePlain.contentEquals(stagePlain)) return null
        decodePlain(basePlain)
        fun hash(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        return BotNativeDuplicateStage(bk, sk, b.lastModifiedTime().toMillis(), s.lastModifiedTime().toMillis(),
            hash(baseBytes), hash(stageBytes))
    }

    fun inspectDuplicateStage(): BotNativeDuplicateStage? = transaction { duplicateStage() }

    private fun hasUnknownSide(names: List<String>): Boolean {
        val base = file.baseFile.name
        val known = setOf("$base.staging", "$base.new", "$base.bak")
        return names.any { it.startsWith("$base.") && it !in known && !it.startsWith("$base.recovery-") }
    }

    // Only fixed presence categories, never file contents, names, counts, or exception details.
    // This is a snapshot, not evidence that any credential is complete or saved.
    fun recoverySupportCode(): String = transaction { publication {
        val names = (file.baseFile.parentFile!!.listFiles() ?: throw IOException("native recovery listing failed"))
            .map { it.name }
        val base = file.baseFile.name
        var bits = 0
        if (base in names) bits = bits or 1
        if ("$base.staging" in names) bits = bits or 2
        if ("$base.new" in names) bits = bits or 4
        if ("$base.bak" in names) bits = bits or 8
        if (names.any { it.startsWith("$base.recovery-") }) bits = bits or 16
        if (names.any { it.startsWith(RESERVATION_PREFIX) }) bits = bits or 32
        if (names.any { it.startsWith(ARCHIVE_PREFIX) }) bits = bits or 64
        if (hasUnknownSide(names)) bits = bits or 128
        "NRS-%02X".format(java.util.Locale.ROOT, bits)
    } }

    /** Called only after explicit confirmation and a fresh device-credential challenge. */
    fun archiveDuplicateStage(reviewed: BotNativeDuplicateStage) = transaction {
        if (duplicateStage() != reviewed) throw BotNativeStoreRecoveryRequired()
        val dir = file.baseFile.parentFile!!
        val archive = File(dir, ARCHIVE_PREFIX + UUID.randomUUID())
        Files.createDirectory(archive.toPath())
        io.syncDirectory(dir)
        var moveStarted = false
        try {
            moveStarted = true
            Files.move(File(file.baseFile.path + ".staging").toPath(), File(archive, "staging").toPath(), StandardCopyOption.ATOMIC_MOVE)
            io.syncDirectory(archive)
            io.syncDirectory(dir)
        } catch (failure: Exception) {
            if (File(file.baseFile.path + ".staging").exists()) throw BotNativeStoreRecoveryRequired(failure)
            if (moveStarted) throw BotNativeStoreOutcomeUnknown(failure)
            throw failure
        }
        // Another fallback can create an unconfirmed copy without taking this lock.
        // Recheck before reporting success; subsequent reads check again as usual.
        try { read(); publication { ensureNoRecovery() } } catch (failure: BotNativeStoreRecoveryRequired) { throw failure }
        catch (failure: Exception) { throw BotNativeStoreOutcomeUnknown(failure) }
        Unit
    }
    // Read compact data produced by the earlier isolated candidate, but never write it.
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
    // Entering the support UI must not trigger AtomicFile's legacy .bak rename.
    fun allForPairingEntry(): List<BotNativeConnection> = transaction {
        if (File(file.baseFile.path + ".bak").exists()) throw BotNativeStoreRecoveryRequired()
        read().filterNot { it.retired }
    }
    fun visible(): List<BotNativeConnection> = transaction { read().filter { !it.retired && it.verified } }
    fun pending(): List<BotNativeConnection> = transaction { read().filter { !it.retired && !it.verified } }
    fun retired(): List<BotNativeConnection> = transaction { read().filter { it.retired } }

    private data class Reservation(val file: File, val created: Long)

    // Reservations contain only an uptime timestamp and a random filename, never credentials.
    // All enumeration, expiry and removal is performed under the store's process lock.
    private fun activeReservations(): List<Reservation> {
        val now = nowMillis()
        require(now >= 0)
        val directory = file.baseFile.parentFile!!
        val candidates = directory.listFiles { _, name -> name.startsWith(RESERVATION_PREFIX) }
            ?: throw IOException("native reservation listing failed")
        if (candidates.size > 64) throw IOException("too many native reservation files")
        val active = ArrayList<Reservation>()
        for (candidate in candidates) {
            val created = if (candidate.isFile && candidate.length() in 1..20) {
                candidate.inputStream().use { input ->
                    val buffer = ByteArray(21)
                    var used = 0
                    while (used < buffer.size) {
                        val count = input.read(buffer, used, buffer.size - used)
                        if (count < 0) break
                        if (count == 0) break
                        used += count
                    }
                    if (used > 20) null else String(buffer, 0, used, Charsets.US_ASCII).toLongOrNull()
                }
            } else null
            if (created == null || created < 0 || created > now || now - created >= RESERVATION_TTL_MS) {
                if (!candidate.delete()) throw IOException("expired native reservation removal failed")
            } else active.add(Reservation(candidate, created))
        }
        return active
    }
    private fun encodedSize(entries: List<BotNativeConnection>) = json.encodeToString(entries).toByteArray(Charsets.UTF_8).size
    private fun ensureCapacity(entries: List<BotNativeConnection>, reservationCount: Int) {
        if (entries.size + reservationCount > 20) throw BotNativeStoreCapacityExceeded()
        val reserved = encodedSize(entries).toLong() + CIPHER_OVERHEAD +
            LIFECYCLE_RESERVE * (entries.size.toLong() + reservationCount) + PAIRING_RESERVE.toLong() * reservationCount
        if (reserved > MAX_FILE_BYTES) throw BotNativeStoreCapacityExceeded()
    }
    private fun createReservation(): Reservation {
        val created = nowMillis().also { require(it >= 0) }
        val marker = File(file.baseFile.parentFile, RESERVATION_PREFIX + UUID.randomUUID())
        check(marker.createNewFile())
        try {
            FileOutputStream(marker).use { output -> output.write(created.toString().toByteArray(Charsets.US_ASCII)); output.fd.sync() }
            io.syncDirectory(file.baseFile.parentFile!!)
            return Reservation(marker, created)
        } catch (failure: Exception) {
            marker.delete()
            throw failure
        }
    }
    private fun removeReservation(reservation: Reservation) {
        if (reservation.file.exists() && !reservation.file.delete()) throw IOException("native reservation removal failed")
    }

    // If a response cannot be confirmed, keep a separate encrypted, unconfirmed copy.
    // It is never promoted or interpreted as an active session by this code.
    private fun retainUnconfirmed(origin: String, session: BotPairingSession, reservation: Reservation): Nothing {
        val recovery = File(file.baseFile.parentFile, file.baseFile.name + ".recovery-" +
            reservation.file.name.removePrefix(RESERVATION_PREFIX))
        try {
            // Publish the blocker before key lookup or encryption, including their failure.
            publication { if (!recovery.createNewFile()) throw IOException("recovery copy unavailable") }
            try { io.syncDirectory(file.baseFile.parentFile!!) } catch (_: Exception) { }
            session.requireOrigin(origin)
            val environment = session.pairedEnvironment(origin)
            val entry = BotNativeConnection(UUID.randomUUID().toString(), origin, session.token, session.sessionJson,
                environmentId = environment, verified = false, environmentFromPairing = environment != null)
            val bytes = cipher.encrypt(json.encodeToString(listOf(entry)).toByteArray(Charsets.UTF_8))
            if (bytes.size > MAX_FILE_BYTES) throw IOException("recovery copy unavailable")
            io.open(recovery).use { output -> output.write(bytes); io.sync(output) }
            io.syncDirectory(file.baseFile.parentFile!!)
            if (!matchesFile(recovery, bytes)) throw IOException("recovery copy not confirmed")
        } catch (failure: Exception) {
            throw BotNativeStoreOutcomeUnknown(failure)
        }
        throw BotNativeStoreRecoveryRequired()
    }

    fun add(origin: String, session: BotPairingSession, verified: Boolean = true): BotNativeConnection = transaction {
        val entries = read()
        prepareKey()
        addLocked(entries, origin, session, verified, reservations = activeReservations().size)
    }
    /** Reserve capacity under lock; never hold that lock while exchanging the one-shot code. */
    fun redeemAndAdd(origin: String, redeem: () -> BotPairingSession): BotNativeConnection {
        val canonical = BotOrigin.parse(origin).value
        val reservation = transaction {
            val entries = read()
            val others = activeReservations()
            ensureCapacity(entries, others.size + 1)
            prepareKey()
            io.syncDirectory(file.baseFile.parentFile!!)
            createReservation()
        }
        try {
            val session = redeem()
            try {
                return transaction {
                    val entries = read()
                    val active = activeReservations()
                    if (active.none { it == reservation }) throw IOException("native pairing reservation expired")
                    val entry = addLocked(entries, canonical, session, false, PAIRING_RESERVE, active.size - 1)
                    try { removeReservation(reservation); io.syncDirectory(file.baseFile.parentFile!!) }
                    catch (failure: Exception) { throw BotNativeStoreOutcomeUnknown(failure) }
                    entry
                }
            } catch (failure: Exception) {
                // A stage may be empty, partial, or absent after an ambiguous rename.
                // Preserve the response even if the base may already contain it.
                try { retainUnconfirmed(canonical, session, reservation) }
                catch (copyFailure: BotNativeStoreOutcomeUnknown) { throw copyFailure }
            }
        } finally {
            // If cleanup cannot obtain the lock or the process dies, later attempts expire it.
            runCatching { transaction { removeReservation(reservation) } }
        }
    }
    private fun addLocked(entries: List<BotNativeConnection>, origin: String, session: BotPairingSession,
                          verified: Boolean, maximumAddition: Int? = null, reservations: Int = 0): BotNativeConnection {
        require(entries.size + reservations < 20)
        val canonicalOrigin = BotOrigin.parse(origin).value
        session.requireOrigin(canonicalOrigin)
        val environment = session.pairedEnvironment(canonicalOrigin)
        val entry = BotNativeConnection(UUID.randomUUID().toString(), canonicalOrigin, session.token, session.sessionJson,
            environmentId = environment, verified = verified, environmentFromPairing = environment != null)
        if (maximumAddition != null && encodedSize(entries + entry).toLong() - encodedSize(entries) > maximumAddition)
            throw IOException("pairing response exceeds reserved capacity")
        if (reservations > 0) ensureCapacity(entries + entry, reservations)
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
        prepareKey()
        write(entries.filterNot { it.id == id && it.retired })
    }
    private fun write(entries: List<BotNativeConnection>) {
        // No writer, including a redeemed pairing, may recreate a missing key here.
        ensureKeystoreKey(KEY_ALIAS, createIfMissing = false)
        val bytes = cipher.encrypt(json.encodeToString(entries).toByteArray(Charsets.UTF_8))
        if (bytes.size > MAX_FILE_BYTES) throw BotNativeStoreCapacityExceeded()
        val staging = File(file.baseFile.parentFile, file.baseFile.name + ".staging")
        var moveStarted = false
        try {
            // Never truncate a stage left by an interruption or a competing writer.
            if (!staging.createNewFile()) throw BotNativeStoreRecoveryRequired()
            // Persist the name before writing so a crash can leave a recovery marker.
            io.syncDirectory(file.baseFile.parentFile!!)
            io.open(staging).use { output -> output.write(bytes); io.sync(output) }
            moveStarted = true
            io.move(staging, file.baseFile)
            io.syncDirectory(file.baseFile.parentFile!!)
        } catch (failure: Exception) {
            // A completed or partial staged copy may be the only surviving credential.
            if (staging.exists()) throw BotNativeStoreRecoveryRequired(failure)
            if (moveStarted) throw BotNativeStoreOutcomeUnknown(failure)
            throw failure
        }
        if (staging.exists()) throw BotNativeStoreRecoveryRequired()
        // Readback must not invoke AtomicFile's destructive .new/.bak cleanup.
        val matches = try { matchesFile(file.baseFile, bytes) } catch (_: IOException) { false }
        try {
            publication {
                ensureNoRecovery()
                if (File(file.baseFile.path + ".new").exists() || File(file.baseFile.path + ".bak").exists())
                    throw BotNativeStoreRecoveryRequired()
                if (!matches) throw BotNativeStoreOutcomeUnknown()
            }
        } catch (failure: BotNativeStoreRecoveryRequired) { throw failure }
        catch (failure: BotNativeStoreOutcomeUnknown) { throw failure }
        catch (failure: Exception) { throw BotNativeStoreOutcomeUnknown(failure) }
    }

    private fun matchesFile(target: File, bytes: ByteArray): Boolean = target.inputStream().use { input ->
            val buffer = ByteArray(8192)
            var offset = 0
            while (offset < bytes.size) {
                val count = input.read(buffer, 0, minOf(buffer.size, bytes.size - offset))
                if (count <= 0) break
                for (i in 0 until count) if (buffer[i] != bytes[offset + i]) return@use false
                offset += count
            }
            offset == bytes.size && input.read() == -1
    }
    companion object {
        private const val MAX_FILE_BYTES = 512 * 1024
        private const val KEY_ALIAS = "mika-woowbot-native-pairings-v1"
        private const val CIPHER_OVERHEAD = 28
        private const val LIFECYCLE_RESERVE = 2048
        private const val PAIRING_RESERVE = 192 * 1024
        private const val RESERVATION_TTL_MS = 45_000L
        private const val RESERVATION_PREFIX = "woowbot-native-reservation-"
        private const val ARCHIVE_PREFIX = "woowbot-native-archive-"
        private const val MAX_ARCHIVES = 64
        private const val LOCK_WAIT_MS = 200L
        private val lock = ReentrantLock()
        private val publicationLock = ReentrantLock()
    }
}
