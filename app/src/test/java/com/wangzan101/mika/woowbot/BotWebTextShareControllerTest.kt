package com.wangzan101.mika.woowbot

import org.junit.Assert.*
import org.junit.Test

class BotWebTextShareControllerTest {
    private val view = Any()
    private val doc = BotWebTextShareController.Document(view, "service", "profile", "https://example.org", 1)
    private val source = BotWebTextShareController.Source(view, "https://example.org", true)
    private val payload = BotWebTextShareController.Payload("hello", "https://example.org/a")
    private inner class Fake : BotWebTextShareController.Host {
        var supplied: BotWebTextShareController.Document? = doc
        var active: BotWebTextShareController.Document? = doc
        var now = 100L
        var decision: ((Boolean) -> Unit)? = null
        var timeout: (() -> Unit)? = null
        var dialogs = 0
        var dismisses = 0
        var launches = 0
        var chooserAccepted = true
        var failConfirm = false
        var beforeLaunch: (() -> Unit)? = null
        override fun authenticate(source: BotWebTextShareController.Source) = supplied
        override fun isCurrent(document: BotWebTextShareController.Document) = active === document
        override fun nowMillis() = now
        override fun confirm(document: BotWebTextShareController.Document, payload: BotWebTextShareController.Payload,
                             answer: (Boolean) -> Unit): () -> Unit {
            dialogs++
            if (failConfirm) throw IllegalStateException("synthetic dialog failure")
            decision = answer
            return { dismisses++ }
        }
        override fun schedule(delayMs: Long, action: () -> Unit): () -> Unit {
            assertEquals(BotWebTextShareController.TIMEOUT_MS, delayMs)
            timeout = action
            return { timeout = null }
        }
        override fun openChooser(payload: BotWebTextShareController.Payload): Boolean {
            launches++; beforeLaunch?.invoke()
            assertEquals("hello\nhttps://example.org/a", payload.sendText())
            return chooserAccepted
        }
    }

    @Test fun absentProofWrongOriginAndSubframesNeverPrompt() {
        val h = Fake(); val c = BotWebTextShareController(h)
        h.supplied = null
        assertFalse(c.request(source, "a", payload) {})
        h.supplied = doc
        assertFalse(c.request(source.copy(mainFrame = false), "a", payload) {})
        assertFalse(c.request(source.copy(origin = "https://evil.example"), "a", payload) {})
        assertFalse(c.request(source.copy(view = Any()), "a", payload) {})
        h.active = null
        assertFalse(c.request(source, "a", payload) {})
        assertEquals(0, h.dialogs); assertEquals(0, h.launches)
    }

    @Test fun onlyPositiveNativeDecisionOpensOneChooser() {
        val h = Fake(); val c = BotWebTextShareController(h); val outcomes = mutableListOf<BotWebTextShareController.Outcome>()
        assertTrue(c.request(source, "a", payload, outcomes::add))
        assertEquals(0, h.launches)
        h.decision!!(true); h.decision!!(true)
        assertEquals(1, h.launches); assertEquals(1, h.dismisses)
        assertEquals(listOf(BotWebTextShareController.Outcome.CHOOSER_OPENED), outcomes)
    }

    @Test fun userCancellationAndRendererCancellationNeverLaunch() {
        val h = Fake(); val c = BotWebTextShareController(h); val outcomes = mutableListOf<BotWebTextShareController.Outcome>()
        assertTrue(c.request(source, "a", payload, outcomes::add))
        assertFalse(c.cancel(source, "wrong"))
        assertFalse(c.cancel(source.copy(mainFrame = false), "a"))
        h.decision!!(false)
        assertEquals(listOf(BotWebTextShareController.Outcome.CANCELLED), outcomes)
        assertTrue(c.request(source, "b", payload, outcomes::add))
        assertTrue(c.cancel(source, "b"))
        h.decision!!(true)
        assertEquals(0, h.launches)
        assertEquals(listOf(BotWebTextShareController.Outcome.CANCELLED, BotWebTextShareController.Outcome.CANCELLED), outcomes)
    }

    @Test fun navigationRevokesOldPromptAndLateDecisionCannotLaunchOrReply() {
        val h = Fake(); val c = BotWebTextShareController(h); val outcomes = mutableListOf<BotWebTextShareController.Outcome>()
        assertTrue(c.request(source, "a", payload, outcomes::add))
        val staleDecision = h.decision!!
        val next = BotWebTextShareController.Document(view, "service", "profile", "https://example.org", 2)
        h.active = next; h.supplied = next
        c.invalidate()
        assertTrue(c.request(source, "b", payload, outcomes::add))
        staleDecision(true)
        assertEquals(0, h.launches); assertTrue(outcomes.isEmpty())
        h.decision!!(true)
        assertEquals(1, h.launches)
    }

    @Test fun staleMessageCannotBeReboundToCurrentGeneration() {
        val h = Fake(); val c = BotWebTextShareController(h)
        val next = BotWebTextShareController.Document(view, "service", "profile", "https://example.org", 2)
        h.active = next // verifier reports the old document as the sender
        assertFalse(c.request(source, "old", payload) {})
        assertEquals(0, h.dialogs)
    }

    @Test fun expiresOrLosesCurrentStateBeforeConfirmation() {
        val h = Fake(); val c = BotWebTextShareController(h); val outcomes = mutableListOf<BotWebTextShareController.Outcome>()
        assertTrue(c.request(source, "a", payload, outcomes::add))
        h.now += BotWebTextShareController.TIMEOUT_MS
        h.decision!!(true)
        assertEquals(listOf(BotWebTextShareController.Outcome.CANCELLED), outcomes)
        assertTrue(c.request(source, "b", payload, outcomes::add))
        h.active = null
        h.decision!!(true)
        assertEquals(0, h.launches); assertEquals(1, outcomes.size)
    }

    @Test fun timerAndDuplicateRequestsAreBounded() {
        val h = Fake(); val c = BotWebTextShareController(h); val outcomes = mutableListOf<BotWebTextShareController.Outcome>()
        assertTrue(c.request(source, "a", payload, outcomes::add))
        assertFalse(c.request(source, "b", payload, outcomes::add))
        val lateDecision = h.decision!!
        h.timeout!!()
        lateDecision(true)
        assertEquals(0, h.launches)
        assertEquals(listOf(BotWebTextShareController.Outcome.CANCELLED), outcomes)
        assertTrue(c.request(source, "b", payload, outcomes::add))
    }

    @Test fun chooserFailureIsNotReportedAsDelivery() {
        val h = Fake(); h.chooserAccepted = false
        val c = BotWebTextShareController(h); val outcomes = mutableListOf<BotWebTextShareController.Outcome>()
        assertTrue(c.request(source, "a", payload, outcomes::add))
        h.decision!!(true)
        assertEquals(listOf(BotWebTextShareController.Outcome.FAILED), outcomes)
    }


    @Test fun failedNativePromptReleasesSlotWithoutLaunching() {
        val h = Fake(); h.failConfirm = true
        val c = BotWebTextShareController(h)
        assertFalse(c.request(source, "a", payload) {})
        assertNull(h.timeout)
        assertEquals(0, h.launches)
        h.failConfirm = false
        assertTrue(c.request(source, "b", payload) {})
    }

    @Test fun invalidationDuringDismissPreventsChooserLaunch() {
        val h = Fake()
        val wrapper = object : BotWebTextShareController.Host by h {
            override fun confirm(document: BotWebTextShareController.Document, payload: BotWebTextShareController.Payload,
                                 answer: (Boolean) -> Unit): () -> Unit {
                val dismiss = h.confirm(document, payload, answer)
                return { dismiss(); h.active = null }
            }
        }
        val c = BotWebTextShareController(wrapper); val outcomes = mutableListOf<BotWebTextShareController.Outcome>()
        assertTrue(c.request(source, "a", payload, outcomes::add))
        h.decision!!(true)
        assertEquals(0, h.launches)
        assertTrue(outcomes.isEmpty())
    }

    @Test fun strictPayloadAndWireRejectFilesGestureClaimsAndUnsafeUrls() {
        assertTrue(BotWebTextShareController.valid(payload))
        for (url in listOf("http://example.org", "javascript:alert(1)", "https://x:password@example.org/", "https://example.org/\n", "https://example.org/\u202Eabc"))
            assertFalse(BotWebTextShareController.valid(BotWebTextShareController.Payload(null, url)))
        assertFalse(BotWebTextShareController.valid(BotWebTextShareController.Payload("a\u202Eb", null)))
        assertFalse(BotWebTextShareController.valid(BotWebTextShareController.Payload("x".repeat(8193), null)))
        assertNotNull(BotWebTextShareWire.decode("""{"v":1,"op":"share","id":"a","text":"hello"}"""))
        assertNotNull(BotWebTextShareWire.decode("""{"v":1,"op":"cancel","id":"a"}"""))
        for (raw in listOf(
            """{"v":1,"op":"share","id":"a","files":[],"text":"x"}""",
            """{"v":1,"op":"share","id":"a","gesture":true,"text":"x"}""",
            """{"v":1,"op":"share","id":"a","title":"x","text":"x"}""",
            """{"v":1,"op":"share","id":"a","text":12}""",
            """{"v":"1","op":"cancel","id":"a"}""",
            """{"v":1,"op":"share","id":"a","url":"http://example.org"}"""
        )) assertNull(raw, BotWebTextShareWire.decode(raw))
    }
}
