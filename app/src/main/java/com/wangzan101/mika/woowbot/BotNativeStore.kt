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
) {
    override fun toString(): String = "BotNativeConnection(id=$id, origin=$origin, token=[redacted], session=[redacted])"
}

/** No credentials or service metadata are backed up; a keystore key protects the complete file. */
internal class BotNativeStore(context: Context) {
    private val file = AtomicFile(File(context.noBackupFilesDir, "woowbot-native-connections.enc"))
    private val cipher = KeystoreKeyCipher("mika-woowbot-native-pairings-v1")
    private val json = Json { ignoreUnknownKeys = true }

    @Synchronized fun all(): List<BotNativeConnection> {
        if (!file.baseFile.exists()) return emptyList()
        require(file.baseFile.length() <= 512 * 1024)
        val bytes = file.openRead().use { it.readBytes() }
        return json.decodeFromString<List<BotNativeConnection>>(cipher.decrypt(bytes).toString(Charsets.UTF_8)).also { entries ->
            require(entries.size <= 20 && entries.map { it.id }.distinct().size == entries.size)
            entries.forEach { require(BotOrigin.parse(it.origin).value == it.origin && it.token.isNotBlank()) }
        }
    }

    @Synchronized fun add(origin: String, session: BotPairingSession): BotNativeConnection {
        val entries = all()
        require(entries.size < 20)
        val entry = BotNativeConnection(UUID.randomUUID().toString(), BotOrigin.parse(origin).value, session.token, session.sessionJson)
        val bytes = cipher.encrypt(json.encodeToString(entries + entry).toByteArray(Charsets.UTF_8))
        val output = file.startWrite()
        try { output.write(bytes); file.finishWrite(output) }
        catch (error: Exception) { file.failWrite(output); throw error }
        return entry
    }
}
