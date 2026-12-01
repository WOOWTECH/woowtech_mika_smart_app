package com.wangzan101.mika.woowbot

import android.content.Context
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

/** Expectations copied from the actual Play baseline, using only external synthetic fixtures. */
class PlayExistingBehaviorTest {
    @Test fun pendingVerificationRetirementAndPushEnvironmentPinRemainCompatible() {
        val store = BotNativeStore(Context(Files.createTempDirectory("play-store-behavior-").toFile()))
        val first = store.add("https://fixture.example", BotPairingSession("synthetic", "{}"), verified = false)
        assertEquals(listOf(first), store.pending())
        assertTrue(store.visible().isEmpty())
        val pinned = requireNotNull(store.pinEnvironment(first, "fixture environment \u2603"))
        assertEquals(pinned, store.pinEnvironment(pinned, "fixture environment \u2603"))
        assertNull(store.pinEnvironment(pinned, "different"))
        val verified = requireNotNull(store.verify(pinned))
        assertEquals(listOf(verified), store.visible())
        assertNotNull(store.retire(verified.id))
        assertTrue(store.all().isEmpty())
        assertEquals(1, store.retired().size)
        store.forgetRetired(verified.id)
        assertTrue(store.retired().isEmpty())
    }

    @Test fun recordsAreNotSilentlyDroppedAtTheConnectionLimit() {
        val store = BotNativeStore(Context(Files.createTempDirectory("play-store-limit-").toFile()))
        repeat(20) { store.add("https://fixture.example", BotPairingSession("synthetic-$it", "{}")) }
        assertTrue(runCatching { store.add("https://fixture.example", BotPairingSession("synthetic-over", "{}")) }.isFailure)
        assertEquals(20, store.all().size)
    }
}
