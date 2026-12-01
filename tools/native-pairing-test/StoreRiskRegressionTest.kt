package com.wangzan101.mika.woowbot

import android.content.Context
import com.wangzan101.mika.settings.KeystoreKeyCipher
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Test

/** Synthetic data and a synthetic key provider only. */
class StoreRiskRegressionTest {
    private val name = "woowbot-native-connections.enc"
    private val origin = "https://fixture.example"

    @Test fun supportClassifiesOnlyPresenceAndPreservesEverySyntheticArtifact() {
        val dir = Files.createTempDirectory("support-snapshot-").toFile()
        val store = BotNativeStore(Context(dir))
        store.add(origin, BotPairingSession("synthetic-secret", "{}"))
        // Establish the stable publication lock before taking the filesystem snapshot.
        assertEquals("NRS-01", store.recoverySupportCode())
        val sides = listOf(".staging", ".new", ".bak", ".recovery-synthetic-secret", ".unknown-synthetic-secret")
        sides.forEachIndexed { index, suffix -> dir.resolve(name + suffix).writeBytes(ByteArray(index) { it.toByte() }) }
        dir.resolve("woowbot-native-reservation-synthetic-secret").writeText("synthetic-secret")
        val archive = dir.resolve("woowbot-native-archive-synthetic-secret").apply { check(mkdir()) }
        archive.resolve("staging").writeText("synthetic-secret")
        fun snapshot() = dir.walkTopDown().filter { it.isFile }.associate { it.relativeTo(dir).path to it.readBytes().toList() }
        val before = snapshot()
        KeystoreKeyCipher.keyAvailable = false
        KeystoreKeyCipher.keyGenerations = 0
        try {
            val code = store.recoverySupportCode()
            assertEquals("NRS-FF", code)
            assertFalse(code.contains("synthetic"))
            assertEquals(0, KeystoreKeyCipher.keyGenerations)
            assertEquals(before, snapshot())
        } finally { KeystoreKeyCipher.keyAvailable = true }
    }

    @Test fun eachSupportCategoryIsFixedAndIndependentOfFileContents() {
        val emptyDir = Files.createTempDirectory("support-empty-").toFile()
        assertEquals("NRS-00", BotNativeStore(Context(emptyDir)).recoverySupportCode())
        val examples = listOf(".staging" to "NRS-03", ".new" to "NRS-05", ".bak" to "NRS-09",
            ".recovery-synthetic" to "NRS-11", ".unknown-synthetic" to "NRS-81")
        for ((suffix, expected) in examples) {
            val dir = Files.createTempDirectory("support-category-").toFile()
            val store = BotNativeStore(Context(dir))
            store.add(origin, BotPairingSession("synthetic", "{}"))
            val base = dir.resolve(name).readBytes()
            for (contents in listOf(byteArrayOf(), byteArrayOf(1, 2, 3), base)) {
                val side = dir.resolve(name + suffix)
                side.writeBytes(contents)
                assertEquals(expected, store.recoverySupportCode())
                assertArrayEquals(contents, side.readBytes())
                assertArrayEquals(base, dir.resolve(name).readBytes())
            }
        }
        for ((prefix, expected) in listOf("woowbot-native-reservation-" to "NRS-21", "woowbot-native-archive-" to "NRS-41")) {
            val dir = Files.createTempDirectory("support-other-category-").toFile()
            val store = BotNativeStore(Context(dir))
            store.add(origin, BotPairingSession("synthetic", "{}"))
            val artifact = dir.resolve(prefix + "synthetic")
            artifact.writeBytes(byteArrayOf(3, 2, 1))
            assertEquals(expected, store.recoverySupportCode())
            assertArrayEquals(byteArrayOf(3, 2, 1), artifact.readBytes())
        }
    }

    @Test fun unknownSideBlocksReadWriteAndDuplicateArchive() {
        val dir = Files.createTempDirectory("support-unknown-").toFile()
        val store = BotNativeStore(Context(dir))
        store.add(origin, BotPairingSession("synthetic", "{}"))
        val base = dir.resolve(name)
        val before = base.readBytes()
        val stage = dir.resolve("$name.staging").apply { writeBytes(before) }
        val reviewed = requireNotNull(store.inspectDuplicateStage())
        val unknown = dir.resolve("$name.unknown-synthetic").apply { writeBytes(byteArrayOf(7, 8)) }
        assertEquals("NRS-83", store.recoverySupportCode())
        assertNull(store.inspectDuplicateStage())
        assertTrue(runCatching { store.archiveDuplicateStage(reviewed) }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        var exchanges = 0
        assertTrue(runCatching { store.redeemAndAdd(origin) { exchanges++; BotPairingSession("new", "{}") } }.isFailure)
        assertEquals(0, exchanges)
        assertArrayEquals(before, base.readBytes())
        assertArrayEquals(before, stage.readBytes())
        assertArrayEquals(byteArrayOf(7, 8), unknown.readBytes())
    }

    @Test fun supportLockContentionDoesNotReturnAClassification() {
        val dir = Files.createTempDirectory("support-locked-").toFile()
        val store = BotNativeStore(Context(dir))
        store.add(origin, BotPairingSession("synthetic", "{}"))
        val before = dir.resolve(name).readBytes()
        val java = File(System.getProperty("java.home"), "bin/java").path
        val child = ProcessBuilder(java, "-Djava.io.tmpdir=" + System.getProperty("java.io.tmpdir"),
            "-cp", System.getProperty("java.class.path"), StorePublicationLockChild::class.java.name, dir.path)
            .redirectErrorStream(true).start()
        try {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
            while (!dir.resolve("synthetic-lock-held").exists() && System.nanoTime() < deadline) Thread.sleep(10)
            assertTrue(dir.resolve("synthetic-lock-held").exists())
            assertTrue(runCatching { store.recoverySupportCode() }.isFailure)
            assertArrayEquals(before, dir.resolve(name).readBytes())
        } finally {
            dir.resolve("synthetic-release").writeText("release")
            if (!child.waitFor(10, TimeUnit.SECONDS)) child.destroyForcibly()
        }
    }

    @Test fun localRefreshReturnsExistingStateAndDoesNotAlterFiles() {
        val dir = Files.createTempDirectory("risk-refresh-local-").toFile()
        val store = BotNativeStore(Context(dir))
        val entry = store.add(origin, BotPairingSession("synthetic", "{}"), verified = false)
        val base = dir.resolve(name)
        val before = base.readBytes()
        val names = dir.listFiles()!!.map { it.name }.toSet()
        assertEquals(listOf(entry), store.refreshLocalAfterUnknown().getOrThrow())
        assertArrayEquals(before, base.readBytes())
        assertEquals(names, dir.listFiles()!!.map { it.name }.toSet())
    }

    @Test fun pairingEntryAndRefreshDoNotRestoreLoneBackup() {
        val dir = Files.createTempDirectory("support-lone-backup-").toFile()
        val store = BotNativeStore(Context(dir))
        store.add(origin, BotPairingSession("synthetic", "{}"))
        val base = dir.resolve(name)
        val backup = dir.resolve("$name.bak")
        val before = base.readBytes()
        Files.move(base.toPath(), backup.toPath())
        assertTrue(runCatching { store.allForPairingEntry() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        assertTrue(store.refreshLocalAfterUnknown().exceptionOrNull() is BotNativeStoreRecoveryRequired)
        assertEquals("NRS-08", store.recoverySupportCode())
        assertFalse(base.exists())
        assertArrayEquals(before, backup.readBytes())
    }

    @Test fun localRefreshKeepsConflictingCopiesBlockedAndUnchanged() {
        for (suffix in listOf(".staging", ".new", ".bak", ".recovery-synthetic")) {
            val dir = Files.createTempDirectory("risk-refresh-conflict-").toFile()
            val store = BotNativeStore(Context(dir))
            store.add(origin, BotPairingSession("synthetic", "{}"))
            val base = dir.resolve(name)
            val before = base.readBytes()
            val side = dir.resolve(name + suffix)
            val partial = byteArrayOf(1, 2, 3)
            side.writeBytes(partial)
            assertTrue(suffix, store.refreshLocalAfterUnknown().exceptionOrNull() is BotNativeStoreRecoveryRequired)
            assertArrayEquals(suffix, before, base.readBytes())
            assertArrayEquals(suffix, partial, side.readBytes())
        }
    }

    @Test fun localRefreshCannotRecreateMissingKey() {
        val dir = Files.createTempDirectory("risk-refresh-key-").toFile()
        val store = BotNativeStore(Context(dir))
        store.add(origin, BotPairingSession("synthetic", "{}"))
        val before = dir.resolve(name).readBytes()
        KeystoreKeyCipher.keyAvailable = false
        KeystoreKeyCipher.keyGenerations = 0
        try {
            assertTrue(store.refreshLocalAfterUnknown().isFailure)
            assertEquals(0, KeystoreKeyCipher.keyGenerations)
            assertArrayEquals(before, dir.resolve(name).readBytes())
        } finally { KeystoreKeyCipher.keyAvailable = true }
    }

    @Test fun firstKeyExistsBeforeOneShotExchange() {
        val dir = Files.createTempDirectory("risk-preflight-").toFile()
        KeystoreKeyCipher.keyAvailable = false
        KeystoreKeyCipher.keyGenerations = 0
        try {
            val entry = BotNativeStore(Context(dir)).redeemAndAdd(origin) {
                assertTrue("key must be created before the one-shot exchange", KeystoreKeyCipher.keyAvailable)
                BotPairingSession("synthetic", "{}")
            }
            assertNotNull(entry)
            assertEquals(1, KeystoreKeyCipher.keyGenerations)
        } finally { KeystoreKeyCipher.keyAvailable = true }
    }

    @Test fun unusableKeyFailsBeforeOneShotExchange() {
        val dir = Files.createTempDirectory("risk-unusable-key-").toFile()
        var calls = 0
        KeystoreKeyCipher.failNext = true
        try {
            assertTrue(runCatching { BotNativeStore(Context(dir)).redeemAndAdd(origin) {
                calls++; BotPairingSession("synthetic", "{}")
            } }.isFailure)
            assertEquals(0, calls)
            assertFalse(dir.resolve(name).exists())
        } finally { KeystoreKeyCipher.failNext = false }
    }

    @Test fun missingKeyForExistingCiphertextNeverGeneratesReplacement() {
        val dir = Files.createTempDirectory("risk-missing-key-").toFile()
        val store = BotNativeStore(Context(dir))
        store.add(origin, BotPairingSession("synthetic", "{}"))
        val before = dir.resolve(name).readBytes()
        KeystoreKeyCipher.keyAvailable = false
        KeystoreKeyCipher.keyGenerations = 0
        try {
            assertTrue(runCatching { store.all() }.isFailure)
            assertEquals(0, KeystoreKeyCipher.keyGenerations)
            assertArrayEquals(before, dir.resolve(name).readBytes())
        } finally { KeystoreKeyCipher.keyAvailable = true }
    }

    @Test fun keyLossAfterRedeemLeavesMarkerAndNeverGeneratesReplacement() {
        val dir = Files.createTempDirectory("risk-lost-after-redeem-").toFile()
        KeystoreKeyCipher.keyAvailable = false
        KeystoreKeyCipher.keyGenerations = 0
        var calls = 0
        try {
            val failure = runCatching { BotNativeStore(Context(dir)).redeemAndAdd(origin) {
                calls++
                assertEquals(1, KeystoreKeyCipher.keyGenerations)
                KeystoreKeyCipher.keyAvailable = false
                BotPairingSession("synthetic", "{}")
            } }.exceptionOrNull()
            assertTrue(failure is BotNativeStoreOutcomeUnknown)
            assertEquals(1, calls)
            assertEquals(1, KeystoreKeyCipher.keyGenerations)
            assertEquals(0L, dir.listFiles()!!.single { it.name.startsWith("$name.recovery-") }.length())
        } finally { KeystoreKeyCipher.keyAvailable = true }
    }

    @Test fun liveReservationPreventsReplacementKeyAndSecondExchange() {
        val dir = Files.createTempDirectory("risk-reserved-key-").toFile()
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        KeystoreKeyCipher.keyAvailable = false
        KeystoreKeyCipher.keyGenerations = 0
        var firstResult: Result<BotNativeConnection>? = null
        val first = Thread { firstResult = runCatching { BotNativeStore(Context(dir)).redeemAndAdd(origin) {
            entered.countDown(); check(release.await(10, TimeUnit.SECONDS)); BotPairingSession("synthetic-first", "{}")
        } } }
        try {
            first.start(); assertTrue(entered.await(10, TimeUnit.SECONDS))
            KeystoreKeyCipher.keyAvailable = false
            var secondCalls = 0
            assertTrue(runCatching { BotNativeStore(Context(dir)).redeemAndAdd(origin) {
                secondCalls++; BotPairingSession("synthetic-second", "{}")
            } }.isFailure)
            assertEquals(0, secondCalls)
            assertEquals(1, KeystoreKeyCipher.keyGenerations)
            release.countDown(); first.join(10000)
            assertFalse(first.isAlive)
            assertTrue(requireNotNull(firstResult).exceptionOrNull() is BotNativeStoreOutcomeUnknown)
            assertEquals(1, KeystoreKeyCipher.keyGenerations)
        } finally { release.countDown(); first.join(10000); KeystoreKeyCipher.keyAvailable = true }
    }

    @Test fun orphanedArchivePreventsCreatingReplacementKeyBeforeRedeem() {
        val dir = Files.createTempDirectory("risk-archive-key-").toFile()
        val archive = dir.resolve("woowbot-native-archive-synthetic")
        check(archive.mkdir())
        val retained = archive.resolve("staging")
        retained.writeBytes(byteArrayOf(1, 2, 3))
        KeystoreKeyCipher.keyAvailable = false
        KeystoreKeyCipher.keyGenerations = 0
        var calls = 0
        try {
            assertTrue(runCatching { BotNativeStore(Context(dir)).redeemAndAdd(origin) {
                calls++; BotPairingSession("synthetic", "{}")
            } }.isFailure)
            assertEquals(0, calls)
            assertEquals(0, KeystoreKeyCipher.keyGenerations)
            assertArrayEquals(byteArrayOf(1, 2, 3), retained.readBytes())
        } finally { KeystoreKeyCipher.keyAvailable = true }
    }

    @Test fun partialRecoveryAfterRedeemHasUnknownOutcome() {
        val dir = Files.createTempDirectory("risk-partial-recovery-").toFile()
        val beforeStore = BotNativeStore(Context(dir))
        beforeStore.add(origin, BotPairingSession("before", "{}"))
        val before = dir.resolve(name).readBytes()
        val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun open(file: File): FileOutputStream {
                if (file.name.endsWith(".staging")) throw IOException("synthetic staging failure")
                if (file.name.contains(".recovery-")) return object : FileOutputStream(file) {
                    override fun write(bytes: ByteArray) { super.write(bytes, 0, 3); throw IOException("synthetic partial recovery") }
                }
                return BotNativeStoreSystemFileIo.open(file)
            }
        }
        var calls = 0
        val failure = runCatching { BotNativeStore(Context(dir), io).redeemAndAdd(origin) {
            calls++; BotPairingSession("after", "{}")
        } }.exceptionOrNull()
        assertTrue("partial recovery must be unknown", failure is BotNativeStoreOutcomeUnknown)
        assertEquals(1, calls)
        assertEquals(3L, dir.listFiles()!!.single { it.name.startsWith("$name.recovery-") }.length())
        assertArrayEquals(before, dir.resolve(name).readBytes())
        assertTrue(runCatching { beforeStore.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
    }

    @Test fun silentShortRecoveryWriteIsUnknown() {
        val dir = Files.createTempDirectory("risk-silent-recovery-").toFile()
        val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun open(file: File): FileOutputStream {
                if (file.name.endsWith(".staging")) throw IOException("synthetic staging failure")
                if (file.name.contains(".recovery-")) return object : FileOutputStream(file) {
                    override fun write(bytes: ByteArray) { super.write(bytes, 0, 3) }
                }
                return BotNativeStoreSystemFileIo.open(file)
            }
        }
        val failure = runCatching { BotNativeStore(Context(dir), io).redeemAndAdd(origin) {
            BotPairingSession("synthetic", "{}")
        } }.exceptionOrNull()
        assertTrue(failure is BotNativeStoreOutcomeUnknown)
        assertEquals(3L, dir.listFiles()!!.single { it.name.startsWith("$name.recovery-") }.length())
    }

    @Test fun recoveryPublishedDuringWriteCannotReportSuccess() {
        val dir = Files.createTempDirectory("risk-racing-recovery-").toFile()
        val pairEntered = CountDownLatch(1)
        val pairRelease = CountDownLatch(1)
        val writing = CountDownLatch(1)
        val writerRelease = CountDownLatch(1)
        val recoveryCreated = CountDownLatch(1)
        val store = BotNativeStore(Context(dir))
        store.add(origin, BotPairingSession("before", "{}"))
        val pairIo = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun open(file: File): FileOutputStream {
                if (file.name.contains(".recovery-")) recoveryCreated.countDown()
                return BotNativeStoreSystemFileIo.open(file)
            }
        }
        val writeIo = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun move(source: File, target: File) {
                BotNativeStoreSystemFileIo.move(source, target)
                writing.countDown()
                check(writerRelease.await(10, TimeUnit.SECONDS))
            }
        }
        var pair: Result<BotNativeConnection>? = null
        var writer: Result<BotNativeConnection>? = null
        val pairThread = Thread { pair = runCatching { BotNativeStore(Context(dir), pairIo).redeemAndAdd(origin) {
            pairEntered.countDown(); check(pairRelease.await(10, TimeUnit.SECONDS)); BotPairingSession("pair", "{}")
        } } }
        val writerThread = Thread { writer = runCatching { BotNativeStore(Context(dir), writeIo).add(origin, BotPairingSession("write", "{}")) } }
        try {
            pairThread.start(); assertTrue(pairEntered.await(10, TimeUnit.SECONDS))
            writerThread.start(); assertTrue(writing.await(10, TimeUnit.SECONDS))
            pairRelease.countDown(); assertTrue(recoveryCreated.await(10, TimeUnit.SECONDS))
            writerRelease.countDown()
            pairThread.join(10000); writerThread.join(10000)
            assertFalse(pairThread.isAlive); assertFalse(writerThread.isAlive)
            assertTrue(requireNotNull(pair).isFailure)
            assertTrue("published recovery must prevent success", requireNotNull(writer).isFailure)
            assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        } finally { pairRelease.countDown(); writerRelease.countDown(); pairThread.join(10000); writerThread.join(10000) }
    }

    @Test fun publicationLockHeldByAnotherProcessMakesCommittedWriteUnknown() {
        val dir = Files.createTempDirectory("risk-publication-process-").toFile()
        val java = File(System.getProperty("java.home"), "bin/java").path
        val child = ProcessBuilder(java, "-Djava.io.tmpdir=" + System.getProperty("java.io.tmpdir"),
            "-cp", System.getProperty("java.class.path"), StorePublicationLockChild::class.java.name, dir.path)
            .redirectErrorStream(true).start()
        try {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
            while (!dir.resolve("synthetic-lock-held").exists() && System.nanoTime() < deadline) Thread.sleep(10)
            assertTrue(dir.resolve("synthetic-lock-held").exists())
            val failure = runCatching { BotNativeStore(Context(dir)).add(origin, BotPairingSession("synthetic", "{}")) }.exceptionOrNull()
            assertTrue(failure is BotNativeStoreOutcomeUnknown)
            assertTrue(dir.resolve(name).isFile)
            dir.resolve("synthetic-release").writeText("release")
            assertTrue(child.waitFor(10, TimeUnit.SECONDS))
            assertEquals(0, child.exitValue())
            assertEquals(1, BotNativeStore(Context(dir)).all().size)
        } finally {
            dir.resolve("synthetic-release").writeText("release")
            if (!child.waitFor(10, TimeUnit.SECONDS)) child.destroyForcibly()
        }
    }
}

object StorePublicationLockChild {
    @JvmStatic fun main(args: Array<String>) {
        val dir = File(args[0])
        RandomAccessFile(dir.resolve("woowbot-native-publication.lock"), "rw").use { handle ->
            handle.channel.lock().use {
                dir.resolve("synthetic-lock-held").writeText("held")
                val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
                while (!dir.resolve("synthetic-release").exists() && System.nanoTime() < deadline) Thread.sleep(10)
                check(dir.resolve("synthetic-release").exists())
            }
        }
    }
}
