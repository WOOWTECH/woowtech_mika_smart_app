package com.wangzan101.mika.woowbot

import org.junit.Assert.*
import org.junit.Test

class BotWebGeolocationPermissionsTest {
    private class Host : BotWebGeolocationPermissions.Host {
        var clock = 0L
        var coarse = false
        var launches = 0
        var requestId = 0L
        var shown: String? = null
        var answer: ((Boolean) -> Unit)? = null
        var timer: (() -> Unit)? = null
        var dismissed = 0
        var failLaunch = false
        override fun nowMillis() = clock
        override fun hasCoarseLocation() = coarse
        override fun requestCoarseLocation(requestId: Long) { this.requestId = requestId; launches++; if (failLaunch) error("synthetic launch failure") }
        override fun schedule(delayMillis: Long, action: () -> Unit): () -> Unit {
            assertEquals(BotWebGeolocationPermissions.TIMEOUT_MS, delayMillis)
            timer = action
            return { timer = null }
        }
        override fun showConsent(origin: String, answer: (Boolean) -> Unit): () -> Unit {
            shown = origin
            this.answer = answer
            return { dismissed++ }
        }
    }

    private val host = Host()
    private val controller = BotWebGeolocationPermissions(host)
    private var current = true
    private val results = mutableListOf<Boolean>()
    private fun request(origin: String = "https://site.example", selected: String = "https://site.example") {
        controller.request(origin, selected, { current }) { results += it }
    }

    @Test fun siteConsentThenSystemAllowRequiresBoth() {
        request("https://SITE.example:443")
        assertEquals("https://site.example", host.shown)
        assertEquals(0, host.launches)
        assertTrue(results.isEmpty())
        host.answer!!(true)
        assertEquals(1, host.launches)
        assertTrue(results.isEmpty())
        host.coarse = true
        controller.systemResult(host.requestId, true)
        assertEquals(listOf(true), results)
        controller.systemResult(host.requestId, true)
        assertEquals(listOf(true), results)
    }

    @Test fun priorSystemGrantStillRequiresSiteConsent() {
        host.coarse = true
        request()
        assertTrue(results.isEmpty())
        host.answer!!(true)
        assertEquals(listOf(true), results)
        assertEquals(0, host.launches)
        request()
        host.answer!!(false)
        assertEquals(listOf(true, false), results)
    }

    @Test fun systemDenialAndReportedGrantWithoutPermissionAreDenied() {
        request(); host.answer!!(true); controller.systemResult(host.requestId, false)
        request(); host.answer!!(true); controller.systemResult(host.requestId, true)
        assertEquals(listOf(false, false), results)
    }

    @Test fun invalidOrForeignOriginIsDeniedBeforeAnyPrompt() {
        for (origin in listOf("https://other.example", "http://192.168.1.4", "https://site.example:444", "https://site.example/path", "https://site.example/?q=1", "https://user@site.example", "not a url")) request(origin)
        assertEquals(List(7) { false }, results)
        assertNull(host.shown)
        assertEquals(0, host.launches)
    }

    @Test fun selectionOrDocumentChangeRejectsBothConsentAndSystemResults() {
        request(); current = false; host.answer!!(true)
        assertEquals(listOf(false), results)
        assertEquals(0, host.launches)
        current = true; request(); host.answer!!(true)
        current = false; host.coarse = true; controller.systemResult(host.requestId, true)
        assertEquals(listOf(false, false), results)
    }

    @Test fun selectionProfileAndGenerationMustStillMatchTheCapturedOwner() {
        var selection = "service-a"
        var profile = "profile-a"
        var generation = 7
        fun open() = controller.request("https://site.example", "https://site.example",
            { selection == "service-a" && profile == "profile-a" && generation == 7 }) { results += it }
        host.coarse = true
        open(); selection = "service-b"; host.answer!!(true)
        selection = "service-a"; open(); profile = "profile-b"; host.answer!!(true)
        profile = "profile-a"; open(); generation++; host.answer!!(true)
        assertEquals(listOf(false, false, false), results)
    }

    @Test fun timeoutAndLateConsentCannotGrant() {
        host.coarse = true
        request()
        val old = host.answer!!
        host.clock = BotWebGeolocationPermissions.TIMEOUT_MS
        old(true)
        assertEquals(listOf(false), results)
        old(true)
        assertEquals(listOf(false), results)
    }

    @Test fun timerAndBackgroundCancelDismissAndReturnOnlyOnce() {
        request(); val old = host.answer!!; host.timer!!()
        assertEquals(listOf(false), results)
        assertEquals(1, host.dismissed)
        old(true); controller.cancel()
        assertEquals(listOf(false), results)
        request(); controller.cancel(); host.answer!!(true)
        assertEquals(listOf(false, false), results)
    }

    @Test fun oldSystemResultCannotSettleNewRequest() {
        request(); host.answer!!(true); controller.cancel()
        request() // Android's old result is outstanding, so this is rejected.
        assertEquals(listOf(false, false), results)
        val oldId = host.requestId
        host.coarse = true; controller.systemResult(oldId, true)
        request(); host.answer!!(true)
        assertEquals(listOf(false, false, true), results)
        assertEquals(1, host.launches)
    }

    @Test fun pendingPermissionIncludesCancelledSystemRequestUntilItsResultIsConsumed() {
        assertFalse(controller.hasPendingPermission())
        request()
        repeat(2) { assertTrue(controller.hasPendingPermission()) }
        assertTrue(results.isEmpty())
        assertEquals(0, host.launches) // Querying cannot advance the consent flow.

        host.answer!!(true)
        val id = host.requestId
        assertTrue(controller.hasPendingPermission())
        controller.cancel()
        assertEquals(listOf(false), results)
        assertTrue(controller.hasPendingPermission()) // The Android result still belongs to this launch.

        host.coarse = true
        controller.systemResult(id + 1, true)
        assertTrue(controller.hasPendingPermission()) // A mismatched result cannot unlock admission.
        controller.systemResult(id, true)
        assertFalse(controller.hasPendingPermission())
        assertEquals(listOf(false), results) // Cancellation cannot be converted into a late grant.

        request()
        assertTrue(controller.hasPendingPermission())
        host.answer!!(true)
        assertFalse(controller.hasPendingPermission())
        assertEquals(listOf(false, true), results)
        assertEquals(1, host.launches)
    }

    @Test fun expiredSystemResultIsDeniedEvenWhenTimerHasNotRun() {
        request(); host.answer!!(true)
        host.clock = BotWebGeolocationPermissions.TIMEOUT_MS
        host.coarse = true; controller.systemResult(host.requestId, true)
        assertEquals(listOf(false), results)
    }

    @Test fun staleSystemResultCannotGrantAnotherOutstandingRequest() {
        request(); host.answer!!(true)
        val oldId = host.requestId
        controller.systemResult(oldId, false)
        request(); host.answer!!(true)
        val newId = host.requestId
        assertNotEquals(oldId, newId)
        host.coarse = true
        controller.systemResult(oldId, true)
        assertEquals(listOf(false), results)
        controller.systemResult(newId, true)
        assertEquals(listOf(false, true), results)
    }

    @Test fun pauseCancelsSiteConsentButNotTheSystemDialogUntilStop() {
        request(); val old = host.answer!!; controller.activityPaused(); old(true)
        assertEquals(listOf(false), results)
        request(); host.answer!!(true); controller.activityPaused()
        assertEquals(listOf(false), results)
        host.coarse = true; controller.systemResult(host.requestId, true)
        assertEquals(listOf(false, true), results)
        host.coarse = false; request(); host.answer!!(true); controller.cancel()
        host.coarse = true; controller.systemResult(host.requestId, true)
        assertEquals(listOf(false, true, false), results)
    }

    @Test fun overlapAndFailedSystemLaunchDoNotLeakOrBlockLaterRequests() {
        request(); val first = host.answer!!; request()
        assertEquals(listOf(false), results)
        host.failLaunch = true; first(true)
        assertEquals(listOf(false, false), results)
        host.failLaunch = false; request(); host.answer!!(false)
        assertEquals(listOf(false, false, false), results)
    }
}
