package com.wangzan101.mika.woowbot

import android.content.Context
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.*
import org.junit.Test

/** Synthetic fixtures are retained; no production file or device is accessed. */
class RecoveryWorkflowTest {
    private val baseName = "woowbot-native-connections.enc"
    private fun fixture(): Pair<File, BotNativeStore> {
        val dir = Files.createTempDirectory("native-recovery-").toFile()
        val store = BotNativeStore(Context(dir))
        val first = store.add("https://fixture.example", BotPairingSession("fixture-a", "{}"))
        store.retire(first.id)
        store.add("https://fixture.example", BotPairingSession("fixture-b", "{}"), verified = false)
        store.add("https://fixture.example", BotPairingSession("fixture-c", "{}"))
        Files.copy(dir.resolve(baseName).toPath(), dir.resolve("$baseName.staging").toPath())
        return dir to store
    }

    @Test fun duplicateIsArchivedWithoutChangingCommittedConnections() {
        val (dir, store) = fixture()
        val before = dir.resolve(baseName).readBytes()
        val reviewed = requireNotNull(store.inspectDuplicateStage())
        assertFalse(reviewed.toString().contains("fixture"))
        store.archiveDuplicateStage(reviewed)
        assertArrayEquals(before, dir.resolve(baseName).readBytes())
        val archived = dir.listFiles()!!.single { it.name.startsWith("woowbot-native-archive-") }
        assertArrayEquals(before, archived.resolve("staging").readBytes())
        assertFalse(dir.resolve("$baseName.staging").exists())
        assertEquals(1, store.retired().size)
        assertEquals(1, store.pending().size)
        assertEquals(1, store.visible().size)
        assertTrue(runCatching { store.archiveDuplicateStage(reviewed) }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
    }

    @Test fun conflictingPartialEmptyOrOtherArtifactsNeverBecomeCandidates() {
        for (kind in listOf("different", "partial", "empty", "new", "backup", "recovery", "reservation", "symlink")) {
            val (dir, store) = fixture()
            val base = dir.resolve(baseName)
            val before = base.readBytes()
            val stage = dir.resolve("$baseName.staging")
            when (kind) {
                "different" -> stage.writeText("synthetic different bytes")
                "partial" -> stage.writeBytes(before.copyOf(8))
                "empty" -> stage.writeBytes(byteArrayOf())
                "new" -> dir.resolve("$baseName.new").writeText("synthetic")
                "backup" -> dir.resolve("$baseName.bak").writeBytes(before)
                "recovery" -> dir.resolve("$baseName.recovery-fixture").writeText("synthetic")
                "reservation" -> dir.resolve("woowbot-native-reservation-fixture").writeText("1")
                "symlink" -> {
                    Files.move(stage.toPath(), dir.resolve("retained-original-stage").toPath())
                    Files.createSymbolicLink(stage.toPath(), base.toPath())
                }
            }
            assertNull(kind, store.inspectDuplicateStage())
            assertTrue(kind, runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
            assertArrayEquals(kind, before, base.readBytes())
            assertTrue(kind, Files.exists(stage.toPath()))
        }
    }

    @Test fun replacementAfterReviewIsRejectedEvenForIdenticalBytes() {
        val (dir, store) = fixture()
        val reviewed = requireNotNull(store.inspectDuplicateStage())
        val stage = dir.resolve("$baseName.staging")
        Files.move(stage.toPath(), dir.resolve("retained-original-stage").toPath())
        Files.copy(dir.resolve(baseName).toPath(), stage.toPath())
        val before = stage.readBytes()
        assertTrue(runCatching { store.archiveDuplicateStage(reviewed) }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        assertArrayEquals(before, stage.readBytes())
        assertTrue(dir.listFiles()!!.none { it.name.startsWith("woowbot-native-archive-") })
    }

    @Test fun inPlaceChangesAfterReviewAreRejectedEvenWithRestoredTimestamps() {
        val (dir, store) = fixture()
        val reviewed = requireNotNull(store.inspectDuplicateStage())
        val base = dir.resolve(baseName).toPath()
        val stage = dir.resolve("$baseName.staging").toPath()
        val baseTime = Files.getLastModifiedTime(base)
        val stageTime = Files.getLastModifiedTime(stage)
        val changed = Files.readAllBytes(base) + " ".toByteArray()
        Files.write(base, changed)
        Files.write(stage, changed)
        Files.setLastModifiedTime(base, baseTime)
        Files.setLastModifiedTime(stage, stageTime)
        assertNotNull(store.inspectDuplicateStage())
        assertTrue(runCatching { store.archiveDuplicateStage(reviewed) }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        assertArrayEquals(changed, Files.readAllBytes(base))
        assertArrayEquals(changed, Files.readAllBytes(stage))
    }

    @Test fun malformedMatchingCopiesAreNeverArchived() {
        val (dir, store) = fixture()
        val malformed = "synthetic invalid encrypted data".toByteArray()
        val base = dir.resolve(baseName)
        val stage = dir.resolve("$baseName.staging")
        base.writeBytes(malformed)
        stage.writeBytes(malformed)
        assertTrue(runCatching { store.inspectDuplicateStage() }.isFailure)
        assertArrayEquals(malformed, base.readBytes())
        assertArrayEquals(malformed, stage.readBytes())
        assertTrue(dir.listFiles()!!.none { it.name.startsWith("woowbot-native-archive-") })
    }

    @Test fun oversizedCopiesAndArchiveLimitFailClosed() {
        val (largeDir, largeStore) = fixture()
        val large = ByteArray(512 * 1024 + 1)
        largeDir.resolve(baseName).writeBytes(large)
        largeDir.resolve("$baseName.staging").writeBytes(large)
        assertNull(largeStore.inspectDuplicateStage())
        assertEquals(large.size.toLong(), largeDir.resolve("$baseName.staging").length())

        val (fullDir, fullStore) = fixture()
        repeat(64) { Files.createDirectory(fullDir.resolve("woowbot-native-archive-fixture-$it").toPath()) }
        assertNull(fullStore.inspectDuplicateStage())
        assertTrue(fullDir.resolve("$baseName.staging").exists())
    }

    @Test fun directorySyncFailurePreservesBothCopies() {
        for (failAt in listOf(1, 2, 3)) {
            val (dir, store) = fixture()
            val reviewed = requireNotNull(store.inspectDuplicateStage())
            val before = dir.resolve(baseName).readBytes()
            var syncs = 0
            val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
                override fun syncDirectory(directory: File) {
                    if (++syncs == failAt) throw IOException("synthetic sync failure")
                    BotNativeStoreSystemFileIo.syncDirectory(directory)
                }
            }
            val failure = runCatching { BotNativeStore(Context(dir), io).archiveDuplicateStage(reviewed) }.exceptionOrNull()
            assertNotNull(failure)
            assertArrayEquals(before, dir.resolve(baseName).readBytes())
            val stage = dir.resolve("$baseName.staging")
            val archive = dir.listFiles()!!.single { it.name.startsWith("woowbot-native-archive-") }
            if (failAt == 1) assertArrayEquals(before, stage.readBytes())
            else {
                assertTrue(failure is BotNativeStoreOutcomeUnknown)
                assertArrayEquals(before, archive.resolve("staging").readBytes())
            }
        }
    }

    @Test fun twoConcurrentReviewsCanArchiveOnlyOnce() {
        val (dir, store) = fixture()
        val reviewed = requireNotNull(store.inspectDuplicateStage())
        val ready = CountDownLatch(2)
        val go = CountDownLatch(1)
        val success = AtomicInteger()
        val threads = (1..2).map {
            Thread {
                ready.countDown()
                if (go.await(10, TimeUnit.SECONDS) && runCatching { BotNativeStore(Context(dir)).archiveDuplicateStage(reviewed) }.isSuccess)
                    success.incrementAndGet()
            }.also { it.start() }
        }
        assertTrue(ready.await(10, TimeUnit.SECONDS))
        go.countDown()
        threads.forEach { it.join(10_000); assertFalse(it.isAlive) }
        assertEquals(1, success.get())
        assertEquals(1, dir.listFiles()!!.count { it.name.startsWith("woowbot-native-archive-") })
        assertEquals(1, store.pending().size)
    }

    @Test fun fallbackArrivingDuringArchiveRemainsBlockedAndPreserved() {
        val (dir, store) = fixture()
        val reviewed = requireNotNull(store.inspectDuplicateStage())
        val recovery = dir.resolve("$baseName.recovery-fixture")
        val contents = "synthetic unconfirmed recovery".toByteArray()
        val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun syncDirectory(directory: File) {
                if (directory.name.startsWith("woowbot-native-archive-")) recovery.writeBytes(contents)
                BotNativeStoreSystemFileIo.syncDirectory(directory)
            }
        }
        assertTrue(runCatching { BotNativeStore(Context(dir), io).archiveDuplicateStage(reviewed) }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        assertArrayEquals(contents, recovery.readBytes())
        assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        val archive = dir.listFiles()!!.single { it.name.startsWith("woowbot-native-archive-") }
        assertArrayEquals(dir.resolve(baseName).readBytes(), archive.resolve("staging").readBytes())
    }

    @Test fun unreadableBaseAfterArchiveReportsUnknownAndPreservesArchivedCopy() {
        val (dir, store) = fixture()
        val reviewed = requireNotNull(store.inspectDuplicateStage())
        val before = dir.resolve(baseName).readBytes()
        val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun syncDirectory(directory: File) {
                if (directory.name.startsWith("woowbot-native-archive-")) {
                    Files.move(dir.resolve(baseName).toPath(), dir.resolve("retained-base").toPath())
                    dir.resolve(baseName).writeBytes("synthetic unreadable data".toByteArray())
                }
                BotNativeStoreSystemFileIo.syncDirectory(directory)
            }
        }
        val failure = runCatching { BotNativeStore(Context(dir), io).archiveDuplicateStage(reviewed) }.exceptionOrNull()
        assertTrue(failure is BotNativeStoreOutcomeUnknown)
        assertArrayEquals(before, dir.resolve("retained-base").readBytes())
        val archive = dir.listFiles()!!.single { it.name.startsWith("woowbot-native-archive-") }
        assertArrayEquals(before, archive.resolve("staging").readBytes())
    }

    @Test fun mutationCannotRaceAnArchiveTransaction() {
        val (dir, store) = fixture()
        val reviewed = requireNotNull(store.inspectDuplicateStage())
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun syncDirectory(directory: File) {
                if (directory.name.startsWith("woowbot-native-archive-")) {
                    entered.countDown()
                    check(release.await(10, TimeUnit.SECONDS))
                }
                BotNativeStoreSystemFileIo.syncDirectory(directory)
            }
        }
        var archiveResult: Result<Unit>? = null
        val archive = Thread { archiveResult = runCatching { BotNativeStore(Context(dir), io).archiveDuplicateStage(reviewed) } }
        archive.start()
        try {
            assertTrue(entered.await(10, TimeUnit.SECONDS))
            val failure = runCatching { BotNativeStore(Context(dir)).add("https://fixture.example", BotPairingSession("fixture-later", "{}")) }.exceptionOrNull()
            assertTrue(failure is IOException)
            assertEquals("native store busy", failure!!.message)
        } finally { release.countDown(); archive.join(10_000) }
        assertFalse(archive.isAlive)
        assertTrue(requireNotNull(archiveResult).isSuccess)
        assertEquals(1, store.pending().size)
    }

    @Test fun processDeathDuringArchivePreservesTheDuplicate() {
        for (point in listOf("before-move", "after-move")) {
            val (dir, _) = fixture()
            val before = dir.resolve(baseName).readBytes()
            val java = File(System.getProperty("java.home"), "bin/java").path
            val child = ProcessBuilder(java, "-Djava.io.tmpdir=" + System.getProperty("java.io.tmpdir"),
                "-cp", System.getProperty("java.class.path"), RecoveryCrashChild::class.java.name, dir.path, point)
                .redirectErrorStream(true).start()
            assertTrue(child.waitFor(15, TimeUnit.SECONDS))
            assertEquals(71, child.exitValue())
            assertArrayEquals(before, dir.resolve(baseName).readBytes())
            val archived = dir.listFiles()!!.single { it.name.startsWith("woowbot-native-archive-") }.resolve("staging")
            val stage = dir.resolve("$baseName.staging")
            assertArrayEquals(before, if (stage.exists()) stage.readBytes() else archived.readBytes())
        }
    }

    @Test fun cooperatingProcessesCannotBothArchive() {
        val (dir, store) = fixture()
        val java = File(System.getProperty("java.home"), "bin/java").path
        val processes = mutableListOf<Process>()
        try {
            // Prepare the reviews sequentially so the test races the archive operations,
            // not their initial 200 ms lock acquisition on a loaded host.
            for (n in 1..2) {
                processes += ProcessBuilder(java, "-Djava.io.tmpdir=" + System.getProperty("java.io.tmpdir"),
                    "-cp", System.getProperty("java.class.path"), RecoveryWorkflowChild::class.java.name, dir.path, n.toString())
                    .redirectErrorStream(true).start()
                val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
                while (!dir.resolve("ready-$n").exists() && System.nanoTime() < deadline) Thread.sleep(10)
                assertTrue(dir.resolve("ready-$n").exists())
            }
            dir.resolve("go").writeText("go")
            processes.forEach { assertTrue(it.waitFor(15, TimeUnit.SECONDS)); assertEquals(0, it.exitValue()) }
            assertEquals(listOf("failed", "success"), (1..2).map { dir.resolve("result-$it").readText() }.sorted())
            assertEquals(1, store.pending().size)
            assertEquals(1, dir.listFiles()!!.count { it.name.startsWith("woowbot-native-archive-") })
        } finally { processes.forEach { if (it.isAlive) it.destroyForcibly() } }
    }
}

object RecoveryCrashChild {
    @JvmStatic fun main(args: Array<String>) {
        val dir = File(args[0]); val point = args[1]
        val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun syncDirectory(directory: File) {
                BotNativeStoreSystemFileIo.syncDirectory(directory)
                if (point == "before-move" && directory == dir ||
                    point == "after-move" && directory.name.startsWith("woowbot-native-archive-")) Runtime.getRuntime().halt(71)
            }
        }
        val store = BotNativeStore(Context(dir), io)
        store.archiveDuplicateStage(requireNotNull(store.inspectDuplicateStage()))
        error("crash point not reached")
    }
}

object RecoveryWorkflowChild {
    @JvmStatic fun main(args: Array<String>) {
        val dir = File(args[0]); val id = args[1]
        val store = BotNativeStore(Context(dir))
        val reviewed = requireNotNull(store.inspectDuplicateStage())
        dir.resolve("ready-$id").writeText("ready")
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
        while (!dir.resolve("go").exists() && System.nanoTime() < deadline) Thread.sleep(10)
        check(dir.resolve("go").exists())
        val result = if (runCatching { store.archiveDuplicateStage(reviewed) }.isSuccess) "success" else "failed"
        dir.resolve("result-$id").writeText(result)
    }
}
