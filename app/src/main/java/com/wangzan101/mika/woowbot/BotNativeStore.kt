package com.wangzan101.mika.woowbot

import android.content.Context
import android.util.AtomicFile
import com.wangzan101.mika.settings.KeystoreKeyCipher
import java.io.File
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

/** No credentials or service metadata are backed up; a keystore key protects the complete file. */
internal class BotNativeStore(context: Context) {
    private val file = AtomicFile(File(context.noBackupFilesDir, "woowbot-native-connections.enc"))
    private val cipher = KeystoreKeyCipher("mika-woowbot-native-pairings-v1")
    private val json = Json { ignoreUnknownKeys = true }

    private fun read(): List<BotNativeConnection> {
        if (!file.baseFile.exists()) return emptyList()
        require(file.baseFile.length() <= 512 * 1024)
        val bytes = file.openRead().use { it.readBytes() }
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
        val output = file.startWrite()
        try { output.write(bytes); file.finishWrite(output) }
        catch (error: Exception) { file.failWrite(output); throw error }
    }
    companion object { private val lock = Any() }
}
