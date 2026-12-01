package com.wangzan101.mika.woowbot

import android.content.Context
import com.wangzan101.mika.settings.KeystoreKeyCipher
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.*
import org.junit.Test

/** Regression fixtures use synthetic connections and private temporary directories only. */
class RecoveryBlockersTest {
    private val name = "woowbot-native-connections.enc"
    private fun dir() = Files.createTempDirectory("play-recovery-blockers-").toFile()

    @Test fun firstKeyFailureHappensBeforeAnyOneShotRedemption() {
        val store = BotNativeStore(Context(dir()))
        var calls = 0
        try {
            KeystoreKeyCipher.failNext = true
            assertTrue(runCatching { store.redeemAndAdd("https://fixture.example") {
                calls++; BotPairingSession("synthetic", "{}")
            } }.isFailure)
            assertEquals(0, calls)
        } finally { KeystoreKeyCipher.failNext = false }
    }

    @Test fun concurrentFirstUseCreatesKeyBeforeEitherExchange() {
        val directory = dir()
        val keyReady = AtomicBoolean(false)
        val missingAtExchange = AtomicInteger()
        val entered = CountDownLatch(2)
        val release = CountDownLatch(1)
        val results = java.util.Collections.synchronizedList(mutableListOf<Result<BotNativeConnection>>())
        KeystoreKeyCipher.encryptHook = { keyReady.set(true) }
        val threads = (1..2).map {
            Thread {
                results.add(runCatching { BotNativeStore(Context(directory)).redeemAndAdd("https://fixture.example") {
                    if (!keyReady.get()) missingAtExchange.incrementAndGet()
                    entered.countDown(); check(release.await(10, TimeUnit.SECONDS))
                    BotPairingSession("synthetic-$it", "{}")
                } })
            }.also { it.start() }
        }
        try {
            assertTrue(entered.await(10, TimeUnit.SECONDS))
            assertEquals(0, missingAtExchange.get())
        } finally {
            release.countDown(); threads.forEach { it.join(10_000) }
            KeystoreKeyCipher.encryptHook = null
        }
        assertEquals(2, results.size)
        assertTrue(results.all { it.isSuccess })
        assertEquals(2, BotNativeStore(Context(directory)).all().size)
    }

    @Test fun emptyOrPartialFallbackReportsUnknownAndRetainsBothMarkers() {
        for (written in listOf(0, 8)) {
            val directory = dir()
            val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
                override fun open(file: File): FileOutputStream = object : FileOutputStream(file) {
                    override fun write(bytes: ByteArray) {
                        val amount = if (file.name.contains(".recovery-")) written else 1
                        super.write(bytes, 0, minOf(amount, bytes.size))
                        throw IOException("synthetic interrupted write")
                    }
                }
            }
            val result = runCatching { BotNativeStore(Context(directory), io).redeemAndAdd("https://fixture.example") {
                BotPairingSession("synthetic", "{}")
            } }
            assertTrue(result.exceptionOrNull() is BotNativeStoreOutcomeUnknown)
            assertTrue(directory.resolve("$name.staging").exists())
            val recovery = directory.listFiles()!!.single { it.name.startsWith("$name.recovery-") }
            assertEquals(written.toLong(), recovery.length())
            assertTrue(runCatching { BotNativeStore(Context(directory)).all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        }
    }

    @Test fun lateFallbackDuringMutationNeverReportsSuccess() {
        val directory = dir()
        val store = BotNativeStore(Context(directory))
        val entry = store.add("https://fixture.example", BotPairingSession("synthetic", "{}"))
        val marker = directory.resolve("$name.recovery-fixture")
        val bytes = "synthetic marker".toByteArray()
        val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun move(source: File, target: File) {
                BotNativeStoreSystemFileIo.move(source, target)
                marker.writeBytes(bytes)
            }
        }
        val outcome = runCatching { BotNativeStore(Context(directory), io).retire(entry.id) }
        assertTrue(outcome.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        assertArrayEquals(bytes, marker.readBytes())
        assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
    }

    @Test fun supportStatusIsReadOnlyAndNeverContainsConnectionData() {
        val codes = mutableSetOf<String>()
        for (suffix in listOf(".new", ".bak", ".staging", ".recovery-fixture")) {
            val directory = dir()
            val store = BotNativeStore(Context(directory))
            store.add("https://fixture.example", BotPairingSession("synthetic-secret", "{}"))
            val base = directory.resolve(name)
            val before = base.readBytes()
            val side = directory.resolve(name + suffix)
            val contents = "synthetic-secret-side".toByteArray()
            side.writeBytes(contents)
            val method = store.javaClass.declaredMethods.single {
                it.name.startsWith("recoverySupportCode") && it.parameterCount == 0 && it.returnType == String::class.java
            }
            val code = method.invoke(store) as String
            assertTrue(code.matches(Regex("NRS-[0-9A-F]{2}")))
            assertFalse(code.contains("synthetic"))
            assertTrue(codes.add(code))
            assertArrayEquals(before, base.readBytes())
            assertArrayEquals(contents, side.readBytes())
        }
    }

    @Test fun unknownOutcomeCanRefreshLocallyWithoutRepeatingTheExchange() {
        val directory = dir()
        val store = BotNativeStore(Context(directory))
        val saved = store.add("https://fixture.example", BotPairingSession("synthetic-saved", "{}"))
        var calls = 0
        assertTrue(runCatching { store.redeemAndAdd("https://fixture.example") {
            calls++; throw BotPairingFailure(BotPairingFailure.Kind.UNAVAILABLE)
        } }.isFailure)
        val refresh = store.javaClass.declaredMethods.single { it.name.startsWith("refreshAfterUnknown") }
        assertEquals(listOf(saved), refresh.invoke(store))
        assertEquals(1, calls)
        val fresh = store.redeemAndAdd("https://fixture.example") {
            calls++; BotPairingSession("synthetic-fresh-invitation", "{}")
        }
        assertEquals(2, calls)
        assertEquals(listOf(saved, fresh), store.all())
        val marker = directory.resolve("$name.recovery-fixture")
        marker.writeBytes(byteArrayOf())
        val blocked = runCatching { refresh.invoke(store) }.exceptionOrNull()
        assertTrue((blocked as? java.lang.reflect.InvocationTargetException)?.targetException is BotNativeStoreRecoveryRequired)
        assertEquals(2, calls)
        assertTrue(marker.exists())
    }
}
