package com.wangzan101.mika.woowbot

import android.content.Context
import com.wangzan101.mika.settings.KeystoreKeyCipher
import java.nio.file.Files
import java.io.File
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.Assert.*
import org.junit.Test

class ReviewStorageTest {
    @Test fun loneUncommittedNewIsPreservedAndFailsClosed() {
        val dir = Files.createTempDirectory("review-new-").toFile()
        try {
            val pending = dir.resolve("woowbot-native-connections.enc.new")
            val bytes = "synthetic uncommitted fixture".toByteArray()
            pending.writeBytes(bytes)
            val store = BotNativeStore(Context(dir))
            assertTrue("uncommitted file cannot be treated as empty", runCatching { store.all() }.isFailure)
            assertTrue(runCatching { store.add("https://fixture.example", BotPairingSession("fixture", "{}")) }.isFailure)
            assertArrayEquals(bytes, pending.readBytes())
        } finally { dir.deleteRecursively() }
    }

    @Test fun uncommittedNewAlongsideBaseNeverDeletesEitherCopy() {
        val dir = Files.createTempDirectory("review-new-base-").toFile()
        try {
            val store = BotNativeStore(Context(dir))
            store.add("https://fixture.example", BotPairingSession("fixture", "{}"))
            val base = dir.resolve("woowbot-native-connections.enc")
            val old = base.readBytes()
            val pending = dir.resolve("woowbot-native-connections.enc.new")
            val bytes = "synthetic uncommitted fixture".toByteArray()
            pending.writeBytes(bytes)
            assertTrue(runCatching { store.all() }.isFailure)
            assertTrue(runCatching { store.add("https://fixture.example", BotPairingSession("other", "{}")) }.isFailure)
            assertArrayEquals(old, base.readBytes())
            assertArrayEquals(bytes, pending.readBytes())
        } finally { dir.deleteRecursively() }
    }

    @Test fun directorySyncFailureReportsAmbiguousOutcomeAfterRename() {
        val dir = Files.createTempDirectory("review-dir-sync-").toFile()
        try {
            val first = BotNativeStore(Context(dir)).add("https://fixture.example", BotPairingSession("first", "{}"))
            val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
                override fun syncDirectory(directory: File) { throw IOException("fixture fsync failed") }
            }
            assertTrue(runCatching { BotNativeStore(Context(dir), io).retire(first.id) }.isFailure)
            // Failure happened after rename: observable new state is possible, not rollback.
            assertTrue(BotNativeStore(Context(dir)).retired().single().retired)
        } finally { dir.deleteRecursively() }
    }

    @Test fun directorySyncPreflightStopsExchangeAndLaterFailureIsAmbiguous() {
        val dir = Files.createTempDirectory("review-pair-dir-sync-").toFile()
        try {
            var calls = 0
            val failing = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
                override fun syncDirectory(directory: File) { throw IOException("fixture fsync unsupported") }
            }
            assertTrue(runCatching { BotNativeStore(Context(dir), failing).redeemAndAdd("https://fixture.example") {
                calls++; BotPairingSession("fixture", "{}")
            } }.isFailure)
            assertEquals(0, calls)
            assertTrue(BotNativeStore(Context(dir)).all().isEmpty())
            var syncs = 0
            val failsAfterRename = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
                override fun syncDirectory(directory: File) {
                    if (++syncs == 2) throw IOException("fixture fsync failed after rename")
                    BotNativeStoreSystemFileIo.syncDirectory(directory)
                }
            }
            assertTrue(runCatching { BotNativeStore(Context(dir), failsAfterRename).redeemAndAdd("https://fixture.example") {
                calls++; BotPairingSession("fixture", "{}")
            } }.isFailure)
            assertEquals(1, calls)
            assertEquals("fixture", BotNativeStore(Context(dir)).pending().single().token)
        } finally { dir.deleteRecursively() }
    }

    @Test fun overReservationResponseFailsAfterExchangeWithoutOverwriting() {
        val dir = Files.createTempDirectory("review-pair-oversize-").toFile()
        try {
            val store = BotNativeStore(Context(dir))
            val previous = store.add("https://fixture.example", BotPairingSession("previous", "{}"))
            var calls = 0
            assertTrue(runCatching { store.redeemAndAdd("https://fixture.example") {
                calls++; BotPairingSession("fixture", "x".repeat(200_000))
            } }.isFailure)
            assertEquals(1, calls)
            assertEquals(listOf(previous), BotNativeStore(Context(dir)).all())
        } finally { dir.deleteRecursively() }
    }

    @Test fun boundedLargeExchangeLeavesRoomForDiscoveryAndLifecycle() {
        val dir = Files.createTempDirectory("review-pair-large-").toFile()
        try {
            val store = BotNativeStore(Context(dir))
            val largeSession = "{\"value\":\"" + "\\\\".repeat(32_000) + "\"}"
            assertTrue(largeSession.toByteArray().size < 64 * 1024)
            val saved = store.redeemAndAdd("https://fixture.example") {
                BotPairingSession("\u0800".repeat(4096), largeSession)
            }
            val pinned = requireNotNull(store.pinEnvironment(saved, "\\".repeat(512)))
            assertFalse(pinned.environmentFromPairing)
            val verified = requireNotNull(store.verify(pinned))
            assertNotNull(store.retire(verified.id))
            assertEquals(listOf(verified.copy(retired = true)), BotNativeStore(Context(dir)).retired())
            assertTrue(dir.resolve("woowbot-native-connections.enc").length() <= 512 * 1024)
        } finally { dir.deleteRecursively() }
    }

    @Test fun abandonedStagingIsPreservedAndNeverPromoted() {
        val dir = Files.createTempDirectory("review-stale-staging-").toFile()
        try {
            val staging = dir.resolve("woowbot-native-connections.enc.staging")
            staging.writeText("uncommitted fixture")
            val store = BotNativeStore(Context(dir))
            assertTrue(runCatching { store.all() }.isFailure)
            assertTrue(runCatching { store.add("https://fixture.example", BotPairingSession("fixture", "{}")) }.isFailure)
            assertEquals("uncommitted fixture", staging.readText())
            assertFalse(dir.resolve("woowbot-native-connections.enc").exists())
        } finally { dir.deleteRecursively() }
    }

    @Test fun abandonedStagingAlongsideCommittedBasePreservesBoth() {
        val dir = Files.createTempDirectory("review-stale-staging-base-").toFile()
        try {
            val store = BotNativeStore(Context(dir))
            store.add("https://fixture.example", BotPairingSession("previous", "{}"))
            val base = dir.resolve("woowbot-native-connections.enc")
            val before = base.readBytes()
            val staging = dir.resolve("woowbot-native-connections.enc.staging")
            staging.writeText("uncommitted fixture")
            assertTrue(runCatching { store.all() }.isFailure)
            assertTrue(runCatching { store.add("https://fixture.example", BotPairingSession("fixture", "{}")) }.isFailure)
            assertArrayEquals(before, base.readBytes())
            assertEquals("uncommitted fixture", staging.readText())
        } finally { dir.deleteRecursively() }
    }

    @Test fun capacityAndCountAreCheckedBeforeExchange() {
        val dir = Files.createTempDirectory("review-capacity-").toFile()
        try {
            val store = BotNativeStore(Context(dir))
            store.add("https://fixture.example", BotPairingSession("fixture", "x".repeat(350_000)))
            var calls = 0
            assertTrue(runCatching { store.redeemAndAdd("https://fixture.example") { calls++; BotPairingSession("fixture", "{}") } }.isFailure)
            assertEquals(0, calls)
            assertEquals(1, store.all().size)
            val countDir = dir.resolve("count").apply { mkdir() }
            val countStore = BotNativeStore(Context(countDir))
            repeat(20) { countStore.add("https://fixture.example", BotPairingSession("fixture-$it", "{}")) }
            assertTrue(runCatching { countStore.redeemAndAdd("https://fixture.example") { calls++; BotPairingSession("fixture", "{}") } }.isFailure)
            assertEquals(0, calls)
            val okDir = dir.resolve("ok").apply { mkdir() }
            val ok = BotNativeStore(Context(okDir))
            val saved = ok.redeemAndAdd("https://fixture.example") { calls++; BotPairingSession("fixture", "{}") }
            assertEquals(1, calls)
            assertEquals(listOf(saved), BotNativeStore(Context(okDir)).pending())
        } finally { dir.deleteRecursively() }
    }

    @Test fun competingExchangesCannotBothConsumeTheLastSlot() {
        val dir = Files.createTempDirectory("review-reservation-race-").toFile()
        val release = CountDownLatch(1)
        var first: Thread? = null
        var second: Thread? = null
        try {
            val store = BotNativeStore(Context(dir))
            repeat(19) { store.add("https://fixture.example", BotPairingSession("fixture-$it", "{}")) }
            val entered = CountDownLatch(1)
            val calls = AtomicInteger()
            var firstResult: Result<BotNativeConnection>? = null
            var secondResult: Result<BotNativeConnection>? = null
            first = Thread { firstResult = runCatching { store.redeemAndAdd("https://fixture.example") {
                calls.incrementAndGet(); entered.countDown(); check(release.await(10, TimeUnit.SECONDS))
                BotPairingSession("first", "{}")
            } } }.also { it.start() }
            assertTrue(entered.await(10, TimeUnit.SECONDS))
            second = Thread { secondResult = runCatching { BotNativeStore(Context(dir)).redeemAndAdd("https://fixture.example") {
                calls.incrementAndGet(); BotPairingSession("second", "{}")
            } } }.also { it.start() }
            release.countDown()
            first.join(10000); second.join(10000)
            assertFalse(first.isAlive); assertFalse(second.isAlive)
            assertTrue(requireNotNull(firstResult).isSuccess)
            assertTrue(requireNotNull(secondResult).isFailure)
            assertEquals(1, calls.get())
            assertEquals(20, store.all().size)
        } finally {
            release.countDown(); first?.join(10000); second?.join(10000); dir.deleteRecursively()
        }
    }

    @Test fun legacyNearLimitCanBeVerifiedAndRetired() {
        val dir = Files.createTempDirectory("review-legacy-limit-").toFile()
        try {
            KeystoreKeyCipher.extraBytes = 28
            val empty = BotNativeConnection("fixture", "https://fixture.example", "fixture", "")
            val size = Json.encodeToString(listOf(empty)).toByteArray().size
            val entry = empty.copy(session = "x".repeat(512 * 1024 - size - 28))
            val fixture = KeystoreKeyCipher("fixture").encrypt(Json.encodeToString(listOf(entry)).toByteArray())
            assertEquals(512 * 1024, fixture.size)
            dir.resolve("woowbot-native-connections.enc").writeBytes(fixture)
            val store = BotNativeStore(Context(dir))
            val verified = requireNotNull(store.verify(entry))
            assertNotNull(store.retire(verified.id))
            assertTrue(BotNativeStore(Context(dir)).retired().single().verified)
        } finally { KeystoreKeyCipher.extraBytes = 0; dir.deleteRecursively() }
    }
}
