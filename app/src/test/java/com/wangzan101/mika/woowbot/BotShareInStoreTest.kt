package com.wangzan101.mika.woowbot

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File
import java.nio.file.Files

/** Copies of shared files and the one-time hand-offs (owner 2026-12-25). Not run yet. */
class BotShareInStoreTest {
    private val root: File = Files.createTempDirectory("share-in-test").toFile()
    private var now = 1_000_000L
    private val store = BotShareInStore(root) { now }

    @After fun clean() { root.deleteRecursively(); BotShareInbox.resetForTest() }

    private fun bytes(n: Int) = ByteArrayInputStream(ByteArray(n) { 7 })

    @Test fun stagesWithinTheLimitAndLeavesNothingWhenTooLong() {
        val session = store.newSession()
        val ok = store.stage(session, 0, "photo.png", bytes(10), maxBytes = 10)
        assertNotNull(ok)
        assertEquals(10L, ok!!.size)
        assertEquals(File(session.dir, "0/photo.png").canonicalFile, ok.file.canonicalFile)
        assertNull(store.stage(session, 1, "big.pdf", bytes(11), maxBytes = 10))
        assertFalse(File(session.dir, "1").exists())
    }

    @Test fun refusesUnsafeNamesAndIndexes() {
        val session = store.newSession()
        for (name in listOf("", ".", "..", "a/b", "a\\b", "a\u0000b")) {
            try { store.stage(session, 0, name, bytes(1), 10); fail(name) } catch (_: IllegalArgumentException) {}
        }
        try { store.stage(session, BotShareInPolicy.MAX_FILES, "a.txt", bytes(1), 10); fail() } catch (_: IllegalArgumentException) {}
        assertNull(store.session("../etc"))
        assertNull(store.session("not-a-session"))
    }

    @Test fun sweepKeepsMikaForADayAndEverythingElseHalfAnHour() {
        val mika = store.newSession(); store.mark(mika.id, BotShareInStore.Target.Mika)
        val web = store.newSession(); store.mark(web.id, BotShareInStore.Target.Web)
        val unclaimed = store.newSession()
        File(root, "stray").mkdirs()
        now += BotShareInPolicy.WEB_KEEP_MS + 1
        store.sweep()
        assertTrue(mika.dir.exists())
        assertFalse(web.dir.exists())
        assertFalse(unclaimed.dir.exists())
        assertFalse(File(root, "stray").exists())
        now += BotShareInPolicy.MIKA_KEEP_MS
        store.sweep()
        assertFalse(mika.dir.exists())
    }

    @Test fun discardRemovesOnlyThatSession() {
        val a = store.newSession(); val b = store.newSession()
        store.discard(a.id)
        assertFalse(a.dir.exists()); assertTrue(b.dir.exists())
        store.discard("../${b.id}")
        assertTrue(b.dir.exists())
    }

    @Test fun mikaHandoffIsTakenOnceAndANewerShareSurvivesAnOlderTake() {
        val first = BotShareInMikaHandoff("1", "hello", emptyList())
        BotShareInbox.offerMika(first)
        val second = BotShareInMikaHandoff("2", "newer", emptyList())
        BotShareInbox.offerMika(second)
        assertNull(BotShareInbox.takeMika("1"))
        assertSame(second, BotShareInbox.takeMika("2"))
        assertNull(BotShareInbox.takeMika("2"))
        assertNull(BotShareInbox.forMika.value)
    }

    @Test fun webOfferIsBoundToServiceAndProfileUsedOnceAndExpires() {
        val file = BotShareInFile("content://io.woowtech.agent.sharein/sharein/x/0/a.png", "a.png", "image/png", 3)
        val offer = BotShareInWebOffer("svc", "woowbot_p1", "s", listOf(file), expiresAt = now + BotShareInPolicy.WEB_OFFER_MS)
        BotShareInbox.offerWeb(offer)
        assertNull(BotShareInbox.peekWeb("other", "woowbot_p1", now))
        // A logout or removal gives the service a new profile: the offer no longer applies.
        assertNull(BotShareInbox.peekWeb("svc", "woowbot_p2", now))
        assertSame(offer, BotShareInbox.peekWeb("svc", "woowbot_p1", now))
        assertTrue(BotShareInbox.endWeb(offer))
        assertFalse(BotShareInbox.endWeb(offer))
        assertNull(BotShareInbox.peekWeb("svc", "woowbot_p1", now))
        val later = BotShareInWebOffer("svc", "woowbot_p1", "s2", listOf(file), expiresAt = now + 10)
        BotShareInbox.offerWeb(later)
        assertNull(BotShareInbox.peekWeb("svc", "woowbot_p1", now + 10))
        assertFalse(BotShareInbox.endWeb(later))
    }
}
