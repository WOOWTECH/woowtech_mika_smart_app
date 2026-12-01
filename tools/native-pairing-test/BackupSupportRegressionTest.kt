package com.wangzan101.mika.woowbot

import android.content.Context
import android.util.AtomicFile
import java.io.File
import java.lang.reflect.InvocationTargetException
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

/** Synthetic-only regression fixtures; original Activity entered via all(). */
class BackupSupportRegressionTest {
    private val name = "woowbot-native-connections.enc"
    private fun fixture(): Pair<File, BotNativeStore> {
        val dir = Files.createTempDirectory("play-support-backup-").toFile()
        val store = BotNativeStore(Context(dir))
        store.add("https://fixture.example", BotPairingSession("synthetic-only-token", "{}"))
        Files.move(dir.resolve(name).toPath(), dir.resolve("$name.bak").toPath())
        return dir to store
    }
    private fun entry(store: BotNativeStore): List<*> {
        val method = store.javaClass.declaredMethods.firstOrNull {
            it.name.startsWith("allForPairingEntry") && it.parameterCount == 0 && it.returnType == List::class.java
        } ?: return store.all() // Reproduce the original Activity call before the entry exists.
        try { return method.invoke(store) as List<*> }
        catch (failure: InvocationTargetException) { throw failure.targetException }
    }

    @Test fun pairingEntryLeavesLoneBackupAndOffersNonSensitiveSupportCode() {
        val (dir, store) = fixture()
        val base = dir.resolve(name); val backup = dir.resolve("$name.bak"); val before = backup.readBytes()
        val result = runCatching { entry(store) }
        assertFalse("pairing entry must not restore backup", base.exists())
        assertArrayEquals(before, backup.readBytes())
        assertTrue(result.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        assertNull(store.inspectDuplicateStage())
        assertEquals("NRS-08", store.recoverySupportCode())
        assertFalse(store.recoverySupportCode().contains("synthetic"))
        assertArrayEquals(before, backup.readBytes()); assertFalse(base.exists())
    }

    @Test fun unknownRefreshLeavesLoneBackupAndDoesNotPromoteData() {
        val (dir, store) = fixture()
        val base = dir.resolve(name); val backup = dir.resolve("$name.bak"); val before = backup.readBytes()
        val result = runCatching { store.refreshAfterUnknown() }
        assertFalse("local refresh must not restore backup", base.exists())
        assertArrayEquals(before, backup.readBytes())
        assertTrue(result.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        assertEquals("NRS-08", store.recoverySupportCode())
    }

    @Test fun normalPairingEntryStillReadsAnUnambiguousBase() {
        val dir = Files.createTempDirectory("play-support-normal-").toFile()
        val store = BotNativeStore(Context(dir))
        val saved = store.add("https://fixture.example", BotPairingSession("synthetic", "{}"))
        val base = dir.resolve(name); val before = base.readBytes()
        val priorAtomicReads = AtomicFile.openReadCalls
        assertEquals(listOf(saved), entry(store))
        assertEquals("pairing entry must not invoke destructive AtomicFile.openRead", priorAtomicReads, AtomicFile.openReadCalls)
        assertArrayEquals(before, base.readBytes())
    }

    @Test fun ordinaryLegacyReadStillRestoresLoneBackup() {
        val (dir, store) = fixture()
        val backup = dir.resolve("$name.bak"); val before = backup.readBytes()
        assertEquals(1, store.all().size)
        assertArrayEquals(before, dir.resolve(name).readBytes())
        assertFalse(backup.exists())
    }

    @Test fun danglingBackupLinkIsStillAReadOnlyBlocker() {
        val dir = Files.createTempDirectory("play-support-backup-link-").toFile()
        val backup = dir.resolve("$name.bak").toPath()
        Files.createSymbolicLink(backup, dir.resolve("synthetic-absent-target").toPath())
        val store = BotNativeStore(Context(dir))
        assertTrue(runCatching { entry(store) }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        assertTrue(Files.isSymbolicLink(backup))
        assertFalse(dir.resolve(name).exists())
        assertEquals("NRS-08", store.recoverySupportCode())
    }
}
