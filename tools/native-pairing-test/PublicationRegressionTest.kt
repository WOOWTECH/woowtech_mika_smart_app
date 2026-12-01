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

/** Bounded, synthetic interleavings; no application data or devices. */
class PublicationRegressionTest {
    private val name = "woowbot-native-connections.enc"
    private val origin = "https://fixture.example"
    private fun directory() = Files.createTempDirectory("play-publication-").toFile()
    private fun recovery(dir: File) = dir.listFiles()!!.filter { it.name.startsWith("$name.recovery-") }
    private fun await(file: File) {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        while (!file.exists() && System.nanoTime() < deadline) Thread.sleep(10)
        assertTrue(file.name, file.exists())
    }
    private fun lockChild(dir: File, publish: Boolean = false): Process {
        val java = File(System.getProperty("java.home"), "bin/java").path
        return ProcessBuilder(java, "-Djava.io.tmpdir=" + System.getProperty("java.io.tmpdir"),
            "-cp", System.getProperty("java.class.path"), PublicationLockChild::class.java.name, dir.path,
            if (publish) "publish" else "hold")
            .redirectErrorStream(true).start()
    }
    private fun stop(child: Process, dir: File) {
        dir.resolve("synthetic-release").writeText("release")
        if (!child.waitFor(10, TimeUnit.SECONDS)) child.destroyForcibly()
    }

    @Test fun committedWriteCannotSucceedWhileAnotherProcessHoldsPublicationLock() {
        val dir = directory()
        val child = lockChild(dir)
        try {
            await(dir.resolve("synthetic-held"))
            val failure = runCatching { BotNativeStore(Context(dir)).add(origin, BotPairingSession("synthetic", "{}")) }.exceptionOrNull()
            assertTrue(failure is BotNativeStoreOutcomeUnknown)
            assertTrue(dir.resolve(name).isFile)
            assertTrue(recovery(dir).isEmpty())
        } finally { stop(child, dir) }
        assertEquals(0, child.exitValue())
        assertEquals(1, BotNativeStore(Context(dir)).all().size)
    }

    @Test fun markerPublishedByAnotherProcessWhileWriteFinishesCannotReportSuccess() {
        val dir = directory()
        val writing = CountDownLatch(1); val release = CountDownLatch(1)
        val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun move(source: File, target: File) {
                BotNativeStoreSystemFileIo.move(source, target)
                writing.countDown(); check(release.await(10, TimeUnit.SECONDS))
            }
        }
        var result: Result<BotNativeConnection>? = null
        val thread = Thread { result = runCatching { BotNativeStore(Context(dir), io).add(origin, BotPairingSession("synthetic", "{}")) } }
        var child: Process? = null
        try {
            thread.start(); assertTrue(writing.await(10, TimeUnit.SECONDS))
            child = lockChild(dir, publish = true); await(dir.resolve("synthetic-held"))
            assertEquals(1, recovery(dir).size)
            release.countDown(); thread.join(10000); assertFalse(thread.isAlive)
            assertTrue(requireNotNull(result).exceptionOrNull() is BotNativeStoreOutcomeUnknown)
            assertEquals(0L, recovery(dir).single().length())
        } finally {
            release.countDown(); thread.join(10000)
            child?.let { stop(it, dir) }
        }
        assertTrue(runCatching { BotNativeStore(Context(dir)).all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
    }

    @Test fun blockedFallbackPublicationReturnsUnknownWithoutClaimingMarker() {
        val dir = directory(); val entered = CountDownLatch(1); val release = CountDownLatch(1)
        var result: Result<BotNativeConnection>? = null
        val thread = Thread { result = runCatching { BotNativeStore(Context(dir)).redeemAndAdd(origin) {
            entered.countDown(); check(release.await(10, TimeUnit.SECONDS)); BotPairingSession("synthetic", "{}")
        } } }
        var child: Process? = null
        try {
            thread.start(); assertTrue(entered.await(10, TimeUnit.SECONDS))
            child = lockChild(dir); await(dir.resolve("synthetic-held"))
            release.countDown(); thread.join(10000); assertFalse(thread.isAlive)
            assertTrue(requireNotNull(result).exceptionOrNull() is BotNativeStoreOutcomeUnknown)
            assertTrue(recovery(dir).isEmpty())
            assertTrue(dir.resolve(name).isFile)
        } finally {
            release.countDown(); thread.join(10000)
            child?.let { stop(it, dir) }
        }
        assertEquals(1, BotNativeStore(Context(dir)).all().size)
    }

    @Test fun archiveCannotReportSuccessWithoutPublicationCheck() {
        val dir = directory()
        val store = BotNativeStore(Context(dir))
        store.add(origin, BotPairingSession("synthetic", "{}"))
        val base = dir.resolve(name).readBytes()
        Files.copy(dir.resolve(name).toPath(), dir.resolve("$name.staging").toPath())
        val reviewed = requireNotNull(store.inspectDuplicateStage())
        val child = lockChild(dir)
        try {
            await(dir.resolve("synthetic-held"))
            assertTrue(runCatching { store.archiveDuplicateStage(reviewed) }.exceptionOrNull() is BotNativeStoreOutcomeUnknown)
            assertArrayEquals(base, dir.resolve(name).readBytes())
            assertArrayEquals(base, dir.listFiles()!!.single { it.name.startsWith("woowbot-native-archive-") }.resolve("staging").readBytes())
        } finally { stop(child, dir) }
    }

    @Test fun encryptionFailureAfterExchangeLeavesEmptyMarkerAndUnknown() {
        val dir = directory()
        val store = BotNativeStore(Context(dir))
        store.add(origin, BotPairingSession("before", "{}"))
        val before = dir.resolve(name).readBytes()
        try {
            val result = runCatching { store.redeemAndAdd(origin) {
                KeystoreKeyCipher.encryptHook = { throw IOException("synthetic key failure") }
                BotPairingSession("after", "{}")
            } }
            assertTrue(result.exceptionOrNull() is BotNativeStoreOutcomeUnknown)
            assertEquals(0L, recovery(dir).single().length())
            assertArrayEquals(before, dir.resolve(name).readBytes())
        } finally { KeystoreKeyCipher.encryptHook = null }
        assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
    }

    @Test fun silentlyShortRecoveryWriteIsUnknownAndRetained() {
        val dir = directory()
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
        assertEquals(3L, recovery(dir).single().length())
        assertTrue(dir.resolve("$name.staging").exists())
    }

    @Test fun publishedFallbackBeforeFinalCheckMakesConcurrentWriterFail() {
        val dir = directory()
        BotNativeStore(Context(dir)).add(origin, BotPairingSession("before", "{}"))
        val pairEntered = CountDownLatch(1); val pairRelease = CountDownLatch(1)
        val writing = CountDownLatch(1); val writeRelease = CountDownLatch(1)
        val published = CountDownLatch(1)
        val pairIo = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun open(file: File): FileOutputStream {
                if (file.name.contains(".recovery-")) published.countDown()
                return BotNativeStoreSystemFileIo.open(file)
            }
        }
        val writeIo = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun move(source: File, target: File) {
                BotNativeStoreSystemFileIo.move(source, target)
                writing.countDown(); check(writeRelease.await(10, TimeUnit.SECONDS))
            }
        }
        var pair: Result<BotNativeConnection>? = null; var writer: Result<BotNativeConnection>? = null
        val pairThread = Thread { pair = runCatching { BotNativeStore(Context(dir), pairIo).redeemAndAdd(origin) {
            pairEntered.countDown(); check(pairRelease.await(10, TimeUnit.SECONDS)); BotPairingSession("pair", "{}")
        } } }
        val writerThread = Thread { writer = runCatching { BotNativeStore(Context(dir), writeIo).add(origin, BotPairingSession("write", "{}")) } }
        try {
            pairThread.start(); assertTrue(pairEntered.await(10, TimeUnit.SECONDS))
            writerThread.start(); assertTrue(writing.await(10, TimeUnit.SECONDS))
            pairRelease.countDown(); assertTrue(published.await(10, TimeUnit.SECONDS))
            assertEquals(1, recovery(dir).size)
            writeRelease.countDown(); pairThread.join(10000); writerThread.join(10000)
            assertFalse(pairThread.isAlive); assertFalse(writerThread.isAlive)
            assertTrue(requireNotNull(pair).exceptionOrNull() is BotNativeStoreRecoveryRequired)
            assertTrue(requireNotNull(writer).exceptionOrNull() is BotNativeStoreRecoveryRequired)
            assertTrue(runCatching { BotNativeStore(Context(dir)).all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        } finally { pairRelease.countDown(); writeRelease.countDown(); pairThread.join(10000); writerThread.join(10000) }
    }

    @Test fun successfulWriteCanPrecedeLaterFallbackPublication() {
        val dir = directory(); val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun open(file: File): FileOutputStream {
                if (file.name.endsWith(".staging")) throw IOException("synthetic staging failure")
                return BotNativeStoreSystemFileIo.open(file)
            }
        }
        var pair: Result<BotNativeConnection>? = null
        val thread = Thread { pair = runCatching { BotNativeStore(Context(dir), io).redeemAndAdd(origin) {
            entered.countDown(); check(release.await(10, TimeUnit.SECONDS)); BotPairingSession("pair", "{}")
        } } }
        try {
            thread.start(); assertTrue(entered.await(10, TimeUnit.SECONDS))
            assertNotNull(BotNativeStore(Context(dir)).add(origin, BotPairingSession("writer", "{}")))
            assertTrue(recovery(dir).isEmpty())
            release.countDown(); thread.join(10000); assertFalse(thread.isAlive)
            assertTrue(requireNotNull(pair).exceptionOrNull() is BotNativeStoreRecoveryRequired)
            assertEquals(1, recovery(dir).size)
        } finally { release.countDown(); thread.join(10000) }
    }
}

object PublicationLockChild {
    @JvmStatic fun main(args: Array<String>) {
        val dir = File(args[0])
        RandomAccessFile(dir.resolve("woowbot-native-publication.lock"), "rw").use { file ->
            file.channel.lock().use {
                if (args[1] == "publish") check(dir.resolve("woowbot-native-connections.enc.recovery-synthetic").createNewFile())
                dir.resolve("synthetic-held").writeText("held")
                val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
                while (!dir.resolve("synthetic-release").exists() && System.nanoTime() < deadline) Thread.sleep(10)
                check(dir.resolve("synthetic-release").exists())
            }
        }
    }
}
