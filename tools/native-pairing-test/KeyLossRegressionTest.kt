package com.wangzan101.mika.woowbot

import android.content.Context
import com.wangzan101.mika.settings.KeystoreKeyCipher
import java.io.IOException
import java.nio.file.Files
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Test

/** Synthetic key-provider state and synthetic private fixture directories only. */
class KeyLossRegressionTest {
    private val base = "woowbot-native-connections.enc"
    private val origin = "https://fixture.example"
    private fun dir() = Files.createTempDirectory("play-key-loss-").toFile()
    private fun reset() {
        KeystoreKeyCipher.keyAvailable = true
        KeystoreKeyCipher.invalidAlias = false
        KeystoreKeyCipher.keyGenerations = 0
        KeystoreKeyCipher.decryptHook = null
    }

    @Test fun firstUseCreatesOneKeyBeforeConcurrentExchanges() {
        val dir = dir(); val entered = CountDownLatch(2); val release = CountDownLatch(1)
        val results = Collections.synchronizedList(mutableListOf<Result<BotNativeConnection>>())
        KeystoreKeyCipher.keyAvailable = false; KeystoreKeyCipher.keyGenerations = 0
        val threads = (1..2).map { n -> Thread { results.add(runCatching {
            BotNativeStore(Context(dir)).redeemAndAdd(origin) {
                check(KeystoreKeyCipher.keyAvailable)
                entered.countDown(); check(release.await(10, TimeUnit.SECONDS))
                BotPairingSession("synthetic-$n", "{}")
            }
        }) } }
        try {
            threads.forEach { it.start() }; assertTrue(entered.await(10, TimeUnit.SECONDS))
            assertEquals(1, KeystoreKeyCipher.keyGenerations)
            release.countDown(); threads.forEach { it.join(10000); assertFalse(it.isAlive) }
            assertEquals(2, results.size); assertTrue(results.all { it.isSuccess })
            assertEquals(2, BotNativeStore(Context(dir)).all().size)
        } finally { release.countDown(); threads.forEach { it.join(10000) }; reset() }
    }

    @Test fun missingKeyForExistingBaseCannotGenerateOrOverwrite() {
        val dir = dir(); val store = BotNativeStore(Context(dir))
        store.add(origin, BotPairingSession("synthetic-old", "{}"))
        val before = dir.resolve(base).readBytes()
        var calls = 0
        KeystoreKeyCipher.keyAvailable = false; KeystoreKeyCipher.keyGenerations = 0
        try {
            val read = runCatching { store.all() }
            val exchange = runCatching { store.redeemAndAdd(origin) { calls++; BotPairingSession("synthetic-new", "{}") } }
            assertTrue(read.isFailure); assertTrue(exchange.isFailure)
            assertEquals(0, calls); assertEquals(0, KeystoreKeyCipher.keyGenerations)
            assertArrayEquals(before, dir.resolve(base).readBytes())
        } finally { reset() }
    }

    @Test fun archiveOrLiveReservationPreventsReplacementAndExchange() {
        for (kind in listOf("archive", "reservation")) {
            val dir = dir()
            val evidence = if (kind == "archive") dir.resolve("woowbot-native-archive-fixture").apply { check(mkdir()) }.resolve("staging")
                else dir.resolve("woowbot-native-reservation-fixture")
            val bytes = if (kind == "reservation") "1000".toByteArray() else byteArrayOf(1, 2, 3)
            evidence.writeBytes(bytes)
            var calls = 0
            KeystoreKeyCipher.keyAvailable = false; KeystoreKeyCipher.keyGenerations = 0
            try {
                val result = runCatching { BotNativeStore(Context(dir), nowMillis = { 1000 }).redeemAndAdd(origin) {
                    calls++; BotPairingSession("synthetic", "{}")
                } }
                assertTrue(kind, result.isFailure); assertEquals(kind, 0, calls)
                assertEquals(kind, 0, KeystoreKeyCipher.keyGenerations); assertArrayEquals(kind, bytes, evidence.readBytes())
            } finally { reset() }
        }
    }

    @Test fun invalidExistingAliasNeverReplacedOrExchanged() {
        val dir = dir(); var calls = 0
        KeystoreKeyCipher.keyAvailable = false; KeystoreKeyCipher.invalidAlias = true; KeystoreKeyCipher.keyGenerations = 0
        try {
            val failure = runCatching { BotNativeStore(Context(dir)).redeemAndAdd(origin) {
                calls++; BotPairingSession("synthetic", "{}")
            } }
            assertTrue(failure.isFailure); assertEquals(0, calls)
            assertEquals(0, KeystoreKeyCipher.keyGenerations); assertTrue(KeystoreKeyCipher.invalidAlias)
            assertFalse(dir.resolve(base).exists())
        } finally { reset() }
    }

    @Test fun failedDecryptSelfTestDoesNotSendOneShotExchange() {
        val dir = dir(); var calls = 0
        KeystoreKeyCipher.decryptHook = { throw IOException("synthetic decrypt unavailable") }
        try {
            val result = runCatching { BotNativeStore(Context(dir)).redeemAndAdd(origin) {
                calls++; BotPairingSession("synthetic", "{}")
            } }
            assertTrue(result.isFailure); assertEquals(0, calls); assertFalse(dir.resolve(base).exists())
        } finally { reset() }
    }

    @Test fun keyLossAfterExchangeRetainsOldBaseAndEmptyMarkerWithoutReplay() {
        val dir = dir(); val store = BotNativeStore(Context(dir))
        store.add(origin, BotPairingSession("synthetic-old", "{}"))
        val before = dir.resolve(base).readBytes(); var calls = 0
        KeystoreKeyCipher.keyGenerations = 0
        try {
            val failure = runCatching { store.redeemAndAdd(origin) {
                calls++; KeystoreKeyCipher.keyAvailable = false; BotPairingSession("synthetic-new", "{}")
            } }.exceptionOrNull()
            assertTrue(failure is BotNativeStoreOutcomeUnknown)
            assertEquals(1, calls); assertEquals(0, KeystoreKeyCipher.keyGenerations)
            assertArrayEquals(before, dir.resolve(base).readBytes())
            assertEquals(0L, dir.listFiles()!!.single { it.name.startsWith("$base.recovery-") }.length())
        } finally { reset() }
        assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
    }

    @Test fun liveExchangeReservationPreventsReplacementAndSecondExchange() {
        val dir = dir(); val entered = CountDownLatch(1); val release = CountDownLatch(1)
        KeystoreKeyCipher.keyAvailable = false; KeystoreKeyCipher.keyGenerations = 0
        var first: Result<BotNativeConnection>? = null
        val thread = Thread { first = runCatching { BotNativeStore(Context(dir)).redeemAndAdd(origin) {
            entered.countDown(); check(release.await(10, TimeUnit.SECONDS)); BotPairingSession("synthetic-first", "{}")
        } } }
        try {
            thread.start(); assertTrue(entered.await(10, TimeUnit.SECONDS))
            KeystoreKeyCipher.keyAvailable = false
            var secondCalls = 0
            val second = runCatching { BotNativeStore(Context(dir)).redeemAndAdd(origin) {
                secondCalls++; BotPairingSession("synthetic-second", "{}")
            } }
            assertTrue(second.isFailure); assertEquals(0, secondCalls); assertEquals(1, KeystoreKeyCipher.keyGenerations)
            release.countDown(); thread.join(10000); assertFalse(thread.isAlive)
            assertTrue(requireNotNull(first).exceptionOrNull() is BotNativeStoreOutcomeUnknown)
            assertEquals(1, KeystoreKeyCipher.keyGenerations)
            assertEquals(0L, dir.listFiles()!!.single { it.name.startsWith("$base.recovery-") }.length())
        } finally { release.countDown(); thread.join(10000); reset() }
    }
}
