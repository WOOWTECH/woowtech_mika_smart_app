package com.wangzan101.mika.woowbot

import android.content.Context
import com.wangzan101.mika.settings.KeystoreKeyCipher
import java.nio.file.Files
import java.io.File
import java.io.IOException
import java.io.FileOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.Assert.*
import org.junit.Test

class ReviewStorageTest {
    @Test fun completedStageOnSyncFailureIsPreservedWithoutDisclosure() {
        val dir = Files.createTempDirectory("review-stage-sync-").toFile()
        try {
            val store = BotNativeStore(Context(dir))
            store.add("https://fixture.example", BotPairingSession("fixture-previous", "{}"))
            val base = dir.resolve("woowbot-native-connections.enc")
            val before = base.readBytes()
            var staged: ByteArray? = null
            var exchanges = 0
            val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
                override fun sync(output: FileOutputStream) {
                    output.flush()
                    staged = dir.resolve("woowbot-native-connections.enc.staging").readBytes()
                    throw IOException("synthetic sync failure")
                }
            }
            val result = runCatching { BotNativeStore(Context(dir), io).redeemAndAdd("https://fixture.example") {
                exchanges++; BotPairingSession("fixture-new", "{}")
            } }
            assertTrue(result.exceptionOrNull() is BotNativeStoreRecoveryRequired)
            assertEquals(NativeStoreFailure.RECOVERY, nativeStoreFailure(result.exceptionOrNull()!!))
            assertTrue(nativeStoreNeedsRefresh(result.exceptionOrNull()!!))
            assertEquals(1, exchanges)
            assertTrue(before.contentEquals(base.readBytes()))
            val stagedNow = dir.resolve("woowbot-native-connections.enc.staging").readBytes()
            assertTrue(stagedNow.isNotEmpty() && requireNotNull(staged).contentEquals(stagedNow))
            val stagedRecords = Json.decodeFromString<List<BotNativeConnection>>(stagedNow.toString(Charsets.UTF_8))
            assertTrue(stagedRecords.any { it.token == "fixture-new" })
            assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        } finally { dir.deleteRecursively() }
    }

    @Test fun expiredExchangeCannotCommitAndCapacityIsReleased() {
        val dir = Files.createTempDirectory("review-reservation-expiry-").toFile()
        val clock = AtomicLong(1000)
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        var first: Thread? = null
        try {
            val store = BotNativeStore(Context(dir), nowMillis = clock::get)
            var firstResult: Result<BotNativeConnection>? = null
            first = Thread { firstResult = runCatching { store.redeemAndAdd("https://fixture.example") {
                entered.countDown(); check(release.await(10, TimeUnit.SECONDS)); BotPairingSession("fixture-expired", "{}")
            } } }.also { it.start() }
            assertTrue(entered.await(10, TimeUnit.SECONDS))
            clock.addAndGet(45_000)
            val next = BotNativeStore(Context(dir), nowMillis = clock::get).redeemAndAdd("https://fixture.example") {
                BotPairingSession("fixture-live", "{}")
            }
            release.countDown(); first.join(10000)
            assertFalse(first.isAlive)
            assertTrue(requireNotNull(firstResult).exceptionOrNull() is BotNativeStoreRecoveryRequired)
            val recovery = dir.listFiles()!!.single { it.name.startsWith("woowbot-native-connections.enc.recovery-") }
            val unconfirmed = Json.decodeFromString<List<BotNativeConnection>>(recovery.readText()).single()
            assertTrue(unconfirmed.token == "fixture-expired" && !unconfirmed.verified)
            assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
            // Fixture-only cleanup; production code never auto-promotes or removes this copy.
            assertTrue(recovery.delete())
            assertTrue(store.pending().single() == next)
            assertTrue(dir.listFiles()!!.none { it.name.startsWith("woowbot-native-reservation-") })
        } finally { release.countDown(); first?.join(10000); dir.deleteRecursively() }
    }

    @Test fun restartPurgesExpiredOrRebootedReservations() {
        val dir = Files.createTempDirectory("review-reservation-restart-").toFile()
        try {
            val marker = dir.resolve("woowbot-native-reservation-fixture")
            marker.writeText("1000")
            var calls = 0
            val store = BotNativeStore(Context(dir), nowMillis = { 46_000 })
            store.redeemAndAdd("https://fixture.example") { calls++; BotPairingSession("fixture", "{}") }
            assertFalse(marker.exists())
            assertEquals(1, calls)
            marker.writeText("90000") // uptime moved backwards on reboot
            BotNativeStore(Context(dir), nowMillis = { 50 }).redeemAndAdd("https://fixture.example") {
                calls++; BotPairingSession("fixture-2", "{}")
            }
            assertFalse(marker.exists())
            assertEquals(2, calls)
        } finally { dir.deleteRecursively() }
    }
    @Test fun pairingNetworkDoesNotBlockReadsOrOtherStoreMutations() {
        val dir = Files.createTempDirectory("review-pair-nonblocking-").toFile()
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val queryDone = CountDownLatch(1)
        var pairing: Thread? = null
        var query: Thread? = null
        try {
            val store = BotNativeStore(Context(dir))
            val pending = store.add("https://fixture.example", BotPairingSession("previous", "{}"), verified = false)
            pairing = Thread { runCatching { store.redeemAndAdd("https://fixture.example") {
                entered.countDown(); check(release.await(10, TimeUnit.SECONDS)); BotPairingSession("new", "{}")
            } } }.also { it.start() }
            assertTrue(entered.await(10, TimeUnit.SECONDS))
            val verified = java.util.concurrent.atomic.AtomicReference<BotNativeConnection?>()
            query = Thread { try { assertEquals(1, store.all().size); verified.set(store.verify(pending)) }
                finally { queryDone.countDown() } }.also { it.start() }
            assertTrue("store operation blocked behind network exchange", queryDone.await(2, TimeUnit.SECONDS))
            assertNotNull(verified.get())
        } finally {
            release.countDown(); pairing?.join(10000); query?.join(10000); dir.deleteRecursively()
        }
    }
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
            var syncs = 0
            val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
                override fun syncDirectory(directory: File) {
                    if (++syncs == 2) throw IOException("fixture fsync failed")
                    BotNativeStoreSystemFileIo.syncDirectory(directory)
                }
            }
            val failure = runCatching { BotNativeStore(Context(dir), io).retire(first.id) }.exceptionOrNull()
            assertTrue(failure is BotNativeStoreOutcomeUnknown)
            assertEquals(NativeStoreFailure.UNKNOWN, nativeStoreFailure(failure!!))
            assertTrue(nativeStoreNeedsRefresh(failure))
            // Failure happened after rename: observable new state is possible, not rollback.
            assertTrue(BotNativeStore(Context(dir)).retired().single().retired)
        } finally { dir.deleteRecursively() }
    }

    @Test fun verifyAfterRenameFailureIsVisibleAndCapturedRetryCannotPromoteAgain() {
        val dir = Files.createTempDirectory("review-verify-unknown-").toFile()
        try {
            val store = BotNativeStore(Context(dir))
            val pending = store.add("https://fixture.example", BotPairingSession("fixture", "{}"), verified = false)
            var syncs = 0
            val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
                override fun syncDirectory(directory: File) {
                    if (++syncs == 2) throw IOException("synthetic directory sync failure")
                    BotNativeStoreSystemFileIo.syncDirectory(directory)
                }
            }
            val failure = runCatching { BotNativeStore(Context(dir), io).verify(pending) }.exceptionOrNull()
            assertTrue(failure is BotNativeStoreOutcomeUnknown)
            assertTrue(nativeStoreNeedsRefresh(failure!!))
            assertEquals(1, store.visible().size)
            assertNull(store.verify(pending))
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
                    if (++syncs == 4) throw IOException("fixture fsync failed after rename")
                    BotNativeStoreSystemFileIo.syncDirectory(directory)
                }
            }
            val result = runCatching { BotNativeStore(Context(dir), failsAfterRename).redeemAndAdd("https://fixture.example") {
                calls++; BotPairingSession("fixture", "{}")
            } }
            assertTrue(result.exceptionOrNull() is BotNativeStoreRecoveryRequired)
            assertEquals(1, calls)
            val base = dir.resolve("woowbot-native-connections.enc")
            assertEquals("fixture", Json.decodeFromString<List<BotNativeConnection>>(base.readText()).single().token)
            val recovery = dir.listFiles()!!.single { it.name.startsWith("woowbot-native-connections.enc.recovery-") }
            assertEquals("fixture", Json.decodeFromString<List<BotNativeConnection>>(recovery.readText()).single().token)
            assertTrue(runCatching { BotNativeStore(Context(dir)).pending() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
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
            val recovery = dir.listFiles()!!.single { it.name.startsWith("woowbot-native-connections.enc.recovery-") }
            assertTrue(recovery.length() in 1..(512L * 1024))
            assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
            assertTrue(recovery.delete())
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

    @Test fun legacyNearLimitFailsClosedWithoutChangingLegacyEncoding() {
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
            val verifyFailure = runCatching { store.verify(entry) }.exceptionOrNull()
            val retireFailure = runCatching { store.retire(entry.id) }.exceptionOrNull()
            assertTrue(verifyFailure is BotNativeStoreCapacityExceeded)
            assertTrue(retireFailure is BotNativeStoreCapacityExceeded)
            assertEquals(NativeStoreFailure.CAPACITY, nativeStoreFailure(retireFailure!!))
            assertFalse(nativeStoreNeedsRefresh(retireFailure))
            assertArrayEquals(fixture, dir.resolve("woowbot-native-connections.enc").readBytes())
            assertEquals(listOf(entry), BotNativeStore(Context(dir)).pending())
        } finally { KeystoreKeyCipher.extraBytes = 0; dir.deleteRecursively() }
    }
}
