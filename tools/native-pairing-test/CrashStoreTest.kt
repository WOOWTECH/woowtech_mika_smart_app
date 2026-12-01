package com.wangzan101.mika.woowbot

import android.content.Context
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.TimeUnit
import kotlinx.serialization.json.Json
import org.junit.Assert.*
import org.junit.Test

/** Synthetic fixtures are deliberately retained in java.io.tmpdir for inspection. */
class CrashStoreTest {
    private val name = "woowbot-native-connections.enc"

    @Test fun processDeathPreservesInterruptedStagesAndReportsRecovery() {
        for (point in listOf("created", "partial", "synced", "renamed")) {
            val dir = Files.createTempDirectory("store-crash-$point-").toFile()
            val store = BotNativeStore(Context(dir))
            store.add("https://fixture.example", BotPairingSession("fixture-before", "{}"))
            val base = dir.resolve(name)
            val before = base.readBytes()
            val java = File(System.getProperty("java.home"), "bin/java").path
            val process = ProcessBuilder(java, "-Djava.io.tmpdir=" + System.getProperty("java.io.tmpdir"),
                "-cp", System.getProperty("java.class.path"), CrashStoreChild::class.java.name, dir.path, point)
                .redirectErrorStream(true).start()
            assertTrue(process.waitFor(15, TimeUnit.SECONDS))
            assertEquals(71, process.exitValue())
            val stage = dir.resolve("$name.staging")
            if (point == "renamed") {
                assertFalse(stage.exists())
                assertEquals(2, BotNativeStore(Context(dir)).all().size)
            } else {
                assertTrue(stage.exists())
                assertArrayEquals(before, base.readBytes())
                val staged = stage.readBytes()
                assertTrue(runCatching { BotNativeStore(Context(dir)).all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
                assertTrue(runCatching { store.add("https://fixture.example", BotPairingSession("fixture-later", "{}")) }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
                assertArrayEquals(staged, stage.readBytes())
                assertArrayEquals(before, base.readBytes())
            }
        }
    }

    @Test fun twoLegacyCopiesRemainUntouchedAndLoneBackupStillReads() {
        val dir = Files.createTempDirectory("store-backup-").toFile()
        val store = BotNativeStore(Context(dir))
        val entry = store.add("https://fixture.example", BotPairingSession("fixture-base", "{}"))
        val base = dir.resolve(name)
        val before = base.readBytes()
        val backup = dir.resolve("$name.bak")
        val other = "synthetic legacy backup".toByteArray()
        backup.writeBytes(other)
        assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        assertTrue(runCatching { store.retire(entry.id) }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        assertArrayEquals(before, base.readBytes())
        assertArrayEquals(other, backup.readBytes())

        val loneDir = Files.createTempDirectory("store-lone-backup-").toFile()
        loneDir.resolve("$name.bak").writeBytes(before)
        assertEquals(listOf(entry), BotNativeStore(Context(loneDir)).all())
    }

    @Test fun readbackNeverConsumesLateLegacySideFiles() {
        for (suffix in listOf(".new", ".bak")) {
            val dir = Files.createTempDirectory("store-readback-").toFile()
            val side = dir.resolve(name + suffix)
            val bytes = "synthetic unconfirmed side file".toByteArray()
            val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
                override fun move(source: File, target: File) {
                    BotNativeStoreSystemFileIo.move(source, target)
                    side.writeBytes(bytes)
                }
            }
            assertTrue(runCatching { BotNativeStore(Context(dir), io).add("https://fixture.example", BotPairingSession("fixture", "{}")) }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
            assertArrayEquals(bytes, side.readBytes())
            assertTrue(dir.resolve(name).exists())
        }
    }

    @Test fun stageDirectorySyncFailureRetainsEmptyMarkerAndBase() {
        val dir = Files.createTempDirectory("store-stage-dir-sync-").toFile()
        val store = BotNativeStore(Context(dir))
        val entry = store.add("https://fixture.example", BotPairingSession("fixture", "{}"))
        val base = dir.resolve(name)
        val before = base.readBytes()
        val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun syncDirectory(directory: File) { throw IOException("synthetic sync failure") }
        }
        assertTrue(runCatching { BotNativeStore(Context(dir), io).retire(entry.id) }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        assertEquals(0L, dir.resolve("$name.staging").length())
        assertArrayEquals(before, base.readBytes())
        assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
    }

    @Test fun redeemedResponseSurvivesFailureBeforeStagingWrite() {
        val dir = Files.createTempDirectory("store-pair-stage-sync-").toFile()
        val store = BotNativeStore(Context(dir))
        store.add("https://fixture.example", BotPairingSession("fixture-before", "{}"))
        val base = dir.resolve(name)
        val before = base.readBytes()
        var syncs = 0
        val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun syncDirectory(directory: File) {
                if (++syncs == 3) throw IOException("synthetic stage directory sync failure")
                BotNativeStoreSystemFileIo.syncDirectory(directory)
            }
        }
        var exchanges = 0
        val failure = runCatching { BotNativeStore(Context(dir), io).redeemAndAdd("https://fixture.example") {
            exchanges++; BotPairingSession("fixture-redeemed", "{}")
        } }.exceptionOrNull()
        assertTrue(failure is BotNativeStoreRecoveryRequired)
        assertEquals(1, exchanges)
        assertArrayEquals(before, base.readBytes())
        assertEquals(0L, dir.resolve("$name.staging").length())
        val recovery = dir.listFiles()!!.single { it.name.startsWith("$name.recovery-") }
        val records = Json.decodeFromString<List<BotNativeConnection>>(recovery.readText())
        assertEquals("fixture-redeemed", records.single().token)
        assertFalse(records.single().verified)
        assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
    }
}

object CrashStoreChild {
    @JvmStatic fun main(args: Array<String>) {
        val dir = File(args[0])
        val point = args[1]
        fun crash(): Nothing { Runtime.getRuntime().halt(71); error("unreachable") }
        val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun syncDirectory(directory: File) {
                BotNativeStoreSystemFileIo.syncDirectory(directory)
                if (point == "created") crash()
            }
            override fun open(file: File): FileOutputStream = if (point == "partial") object : FileOutputStream(file) {
                override fun write(bytes: ByteArray) { super.write(bytes, 0, minOf(8, bytes.size)); fd.sync(); crash() }
            } else BotNativeStoreSystemFileIo.open(file)
            override fun sync(output: FileOutputStream) {
                BotNativeStoreSystemFileIo.sync(output)
                if (point == "synced") crash()
            }
            override fun move(source: File, target: File) {
                BotNativeStoreSystemFileIo.move(source, target)
                if (point == "renamed") crash()
            }
        }
        BotNativeStore(Context(dir), io).add("https://fixture.example", BotPairingSession("fixture-after", "{}"))
        error("crash point not reached")
    }
}
