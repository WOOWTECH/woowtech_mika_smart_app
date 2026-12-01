package com.wangzan101.mika.woowbot

import android.content.Context
import com.wangzan101.mika.settings.KeystoreKeyCipher
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

/** Exercises the actual store with a synthetic JVM AES-GCM stand-in, not Android Keystore. */
class RecoveryCipherIntegrityTest {
    @Test fun independentlyEncryptedIdenticalBytesAreRecoverable() {
        val dir = Files.createTempDirectory("store-recovery-fresh-nonce-").toFile()
        val store = BotNativeStore(Context(dir))
        val entry = store.add("https://fixture.example", BotPairingSession("fixture-unique", "{}"), verified = false)
        val base = dir.resolve("woowbot-native-connections.enc")
        val stage = dir.resolve("woowbot-native-connections.enc.staging")
        val original = base.readBytes()
        val cipher = KeystoreKeyCipher("synthetic")
        val plain = cipher.decrypt(original)
        val other = cipher.encrypt(plain)
        assertFalse(original.contentEquals(other))
        stage.writeBytes(other)
        val reviewed = requireNotNull(store.inspectDuplicateStage())
        val time = Files.getLastModifiedTime(stage.toPath())
        val replacement = cipher.encrypt(plain)
        stage.writeBytes(replacement)
        Files.setLastModifiedTime(stage.toPath(), time)
        assertTrue(runCatching { store.archiveDuplicateStage(reviewed) }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        store.archiveDuplicateStage(requireNotNull(store.inspectDuplicateStage()))
        assertArrayEquals(original, base.readBytes())
        val archive = dir.listFiles()!!.single { it.name.startsWith("woowbot-native-archive-") }.resolve("staging")
        assertArrayEquals(replacement, archive.readBytes())
        assertEquals(entry, store.pending().single())

        // Even a harmless-looking serialization difference may contain future fields.
        val different = plain.toString(Charsets.UTF_8).replace("fixture-unique", "fixture-uniquf").toByteArray()
        assertEquals(plain.size, different.size)
        stage.writeBytes(cipher.encrypt(different))
        assertNull(store.inspectDuplicateStage())
        stage.writeBytes(cipher.encrypt(plain + " ".toByteArray()))
        assertNull(store.inspectDuplicateStage())
        assertTrue(stage.exists())
    }

    @Test fun encryptedDuplicateArchivesButMatchingTamperedCopiesAreRejected() {
        val dir = Files.createTempDirectory("store-recovery-gcm-").toFile()
        val store = BotNativeStore(Context(dir))
        val credential = "fixture-unique-credential"
        val entry = store.add("https://fixture.example", BotPairingSession(credential, "{}"), verified = false)
        val base = dir.resolve("woowbot-native-connections.enc")
        val stage = dir.resolve("woowbot-native-connections.enc.staging")
        val encrypted = base.readBytes()
        assertFalse(encrypted.toString(Charsets.ISO_8859_1).contains(credential))
        stage.writeBytes(encrypted)
        store.archiveDuplicateStage(requireNotNull(store.inspectDuplicateStage()))
        assertEquals(entry, store.pending().single())
        val archive = dir.listFiles()!!.single { it.name.startsWith("woowbot-native-archive-") }.resolve("staging")
        assertArrayEquals(encrypted, archive.readBytes())

        val tampered = encrypted.copyOf().also { it[it.lastIndex] = (it.last().toInt() xor 1).toByte() }
        base.writeBytes(tampered)
        stage.writeBytes(tampered)
        assertTrue(runCatching { store.inspectDuplicateStage() }.isFailure)
        assertArrayEquals(tampered, base.readBytes())
        assertArrayEquals(tampered, stage.readBytes())
        assertEquals(1, dir.listFiles()!!.count { it.name.startsWith("woowbot-native-archive-") })
    }
}
