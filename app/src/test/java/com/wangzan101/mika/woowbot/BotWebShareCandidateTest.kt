package com.wangzan101.mika.woowbot

import java.nio.file.Files
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

class BotWebShareCandidateTest {
    private lateinit var root: java.nio.file.Path
    private var now = 1000L
    private val view = Any()
    private val binding = BotWebShareCandidate.Binding(view, "service", "profile", "https://example.org", 1)
    private val source = BotWebShareCandidate.Source(view, "https://example.org", true)
    private lateinit var candidate: BotWebShareCandidate
    private fun text() = BotWebShareCandidate.Input(text = "hello", url = "https://other.example/path?q=1")
    private fun file(bytes: ByteArray = "example".toByteArray(), type: String = "text/plain") =
        BotWebShareCandidate.Input(files = listOf(BotWebShareCandidate.FileInput(type, bytes)))
    private fun offer(input: BotWebShareCandidate.Input = text()) = candidate.offer(binding, binding, source, input)

    @Before fun setup() { root = Files.createTempDirectory("web-share-test-"); candidate = BotWebShareCandidate(root) { now } }
    @After fun cleanup() {
        candidate.invalidate()
        Files.newDirectoryStream(root).use { assertFalse("staging not empty", it.iterator().hasNext()) }
        Files.delete(root)
    }

    @Test fun onlyCurrentMainFrameAtSelectedOriginCanOffer() {
        assertNull(candidate.offer(binding, binding, source.copy(mainFrame = false), text()))
        assertNull(candidate.offer(binding, binding, source.copy(origin = "https://evil.example"), text()))
        assertNull(candidate.offer(binding, binding, source.copy(view = Any()), text()))
        assertNull(candidate.offer(binding, binding.copy(generation = 2), source, text()))
        assertNull(candidate.offer(binding, binding.copy(profile = "other"), source, text()))
        assertNotNull(offer())
    }

    @Test fun explicitApprovalIsOneShotAndRechecksTheNativeDocument() {
        val first = offer()!!
        assertNull(offer())
        assertNull(candidate.approveFromNativeConfirmation(first, binding.copy(generation = 2)))
        assertNull(candidate.approveFromNativeConfirmation(first, binding))
        val second = offer()!!
        val result = candidate.approveFromNativeConfirmation(second, binding)!!
        assertEquals("hello", result.text)
        assertEquals("https://other.example/path?q=1", result.url)
        assertNull(candidate.approveFromNativeConfirmation(second, binding))
    }

    @Test fun validationRejectsUnsafeSchemesOversizeAndBadFileTypes() {
        for (url in listOf("javascript:alert(1)", "https://name:secret@example.org/", "https://example.org/\n", "file:///tmp/a"))
            assertNull(offer(BotWebShareCandidate.Input(url = url)))
        assertNull(offer(BotWebShareCandidate.Input(text = "x".repeat(BotWebShareCandidate.MAX_TEXT + 1))))
        assertNull(offer(BotWebShareCandidate.Input(text = "a\u0000b")))
        assertNull(offer(file("abc".toByteArray(), "image/png")))
        assertNull(offer(file("abc".toByteArray(), "application/octet-stream")))
        assertNull(offer(file(byteArrayOf(0xff.toByte()), "text/plain")))
        assertNull(offer(file(ByteArray(BotWebShareCandidate.MAX_FILE_BYTES + 1))))
        val tooManyBytes = List(3) { BotWebShareCandidate.FileInput("text/plain", ByteArray(BotWebShareCandidate.MAX_FILE_BYTES) { 65 }) }
        assertNull(offer(BotWebShareCandidate.Input(files = tooManyBytes)))
        assertNotNull(offer(BotWebShareCandidate.Input(url = "https://example.org/")))
    }

    @Test fun fileSnapshotIsStagedOnlyAfterApprovalAndRemovedOnCancellation() {
        val content = "original".toByteArray()
        val ticket = offer(file(content))!!
        Files.newDirectoryStream(root).use { assertFalse(it.iterator().hasNext()) }
        content.fill(0)
        val prepared = candidate.approveFromNativeConfirmation(ticket, binding)!!
        val path = prepared.files.single().path
        assertEquals("original", Files.readAllBytes(path).toString(Charsets.UTF_8))
        assertEquals("text/plain", prepared.files.single().type)
        candidate.cancel(ticket)
        assertFalse(Files.exists(path))
        assertNotNull(offer())
    }

    @Test fun navigationAndTimeoutRemoveStagedFilesAndRejectStaleTickets() {
        val first = offer(file())!!
        val path = candidate.approveFromNativeConfirmation(first, binding)!!.files.single().path
        candidate.invalidate()
        assertFalse(Files.exists(path))
        assertNull(candidate.approveFromNativeConfirmation(first, binding))
        val second = offer(file())!!
        val next = candidate.approveFromNativeConfirmation(second, binding)!!
        now = next.expiresAt
        candidate.expire()
        assertFalse(Files.exists(next.files.single().path))
        val third = offer()!!
        now += BotWebShareCandidate.APPROVAL_MS
        assertNull(candidate.approveFromNativeConfirmation(third, binding))
    }


    @Test fun staleCancellationCannotDeleteANewerRequest() {
        val old = offer(file())!!
        candidate.cancel(old)
        val next = offer(file())!!
        val staged = candidate.approveFromNativeConfirmation(next, binding)!!
        candidate.cancel(old)
        assertTrue(Files.exists(staged.files.single().path))
        candidate.cancel(next)
        assertFalse(Files.exists(staged.files.single().path))
    }

    @Test fun stagingFailureReleasesTheRequestWithoutLeavingFiles() {
        val ticket = offer(file())!!
        Files.delete(root)
        try {
            candidate.approveFromNativeConfirmation(ticket, binding)
            fail("Missing private staging root must fail")
        } catch (_: IllegalArgumentException) {
            // This request is released even though the host failed to prepare its private directory.
        } finally {
            Files.createDirectory(root)
        }
        assertNotNull(offer())
    }


    @Test fun cancellationDuringStagingWaitsAndRemovesTheCompletedFile() {
        val reached = java.util.concurrent.CountDownLatch(1)
        val release = java.util.concurrent.CountDownLatch(1)
        val calls = java.util.concurrent.atomic.AtomicInteger()
        val pool = java.util.concurrent.Executors.newFixedThreadPool(2)
        candidate = BotWebShareCandidate(root) {
            if (calls.incrementAndGet() == 3) {
                reached.countDown()
                check(release.await(5, java.util.concurrent.TimeUnit.SECONDS))
            }
            now
        }
        try {
            val ticket = offer(file())!!
            val approval = pool.submit<BotWebShareCandidate.Prepared?> { candidate.approveFromNativeConfirmation(ticket, binding) }
            assertTrue(reached.await(5, java.util.concurrent.TimeUnit.SECONDS))
            val cancel = pool.submit { candidate.cancel(ticket) }
            release.countDown()
            val prepared = approval.get(5, java.util.concurrent.TimeUnit.SECONDS)!!
            cancel.get(5, java.util.concurrent.TimeUnit.SECONDS)
            assertFalse(Files.exists(prepared.files.single().path))
        } finally {
            release.countDown()
            pool.shutdownNow()
        }
    }

    @Test fun supportedTypesAndStaleClockAreHandled() {
        val examples = listOf(
            "image/png" to byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 13, 10, 26, 10),
            "image/jpeg" to byteArrayOf(0xff.toByte(), 0xd8.toByte(), 0xff.toByte()),
            "application/pdf" to "%PDF-1.7".toByteArray(),
        )
        for ((type, bytes) in examples) {
            val ticket = offer(file(bytes, type))!!
            val staged = candidate.approveFromNativeConfirmation(ticket, binding)!!
            assertArrayEquals(bytes, Files.readAllBytes(staged.files.single().path))
            candidate.cancel(ticket)
        }
        val ticket = offer()!!
        now = 999
        assertNull(candidate.approveFromNativeConfirmation(ticket, binding))
    }
}
