package com.wangzan101.mika.woowbot

import com.wangzan101.mika.woowbot.BotServiceLoadErrors.ERROR_CONNECT
import com.wangzan101.mika.woowbot.BotServiceLoadErrors.ERROR_FAILED_SSL_HANDSHAKE
import com.wangzan101.mika.woowbot.BotServiceLoadErrors.ERROR_HOST_LOOKUP
import com.wangzan101.mika.woowbot.BotServiceLoadErrors.ERROR_IO
import com.wangzan101.mika.woowbot.BotServiceLoadErrors.ERROR_TIMEOUT
import com.wangzan101.mika.woowbot.BotServiceLoadErrors.ERROR_TOO_MANY_REQUESTS
import com.wangzan101.mika.woowbot.BotServiceLoadErrors.ERROR_UNKNOWN
import org.junit.Assert.*
import org.junit.Test

class BotServiceLoadErrorTest {
    private fun web(code: Int, description: String? = null, online: Boolean? = true, lan: Boolean = false) =
        BotServiceLoadErrors.fromWebError(code, description, online, lan)

    @Test fun constantsMatchAndroidWebViewClient() {
        // Values of android.webkit.WebViewClient.ERROR_*; repeated in main code so the mapping runs on the JVM.
        assertEquals(-1, ERROR_UNKNOWN)
        assertEquals(-2, ERROR_HOST_LOOKUP)
        assertEquals(-6, ERROR_CONNECT)
        assertEquals(-7, ERROR_IO)
        assertEquals(-8, ERROR_TIMEOUT)
        assertEquals(-11, ERROR_FAILED_SSL_HANDSHAKE)
        assertEquals(-15, ERROR_TOO_MANY_REQUESTS)
    }

    @Test fun chromiumNetErrorNamesWinOverTheCoarseCode() {
        assertEquals(BotLoadFailure.OFFLINE, web(ERROR_HOST_LOOKUP, "net::ERR_INTERNET_DISCONNECTED"))
        assertEquals(BotLoadFailure.HOST_NOT_FOUND, web(ERROR_HOST_LOOKUP, "net::ERR_NAME_NOT_RESOLVED"))
        assertEquals(BotLoadFailure.CERTIFICATE, web(ERROR_FAILED_SSL_HANDSHAKE, "net::ERR_CERT_AUTHORITY_INVALID"))
        assertEquals(BotLoadFailure.CERTIFICATE, web(ERROR_UNKNOWN, "net::ERR_SSL_PROTOCOL_ERROR"))
        assertEquals(BotLoadFailure.TIMEOUT, web(ERROR_TIMEOUT, "net::ERR_CONNECTION_TIMED_OUT"))
        assertEquals(BotLoadFailure.TIMEOUT, web(ERROR_UNKNOWN, "net::ERR_TIMED_OUT"))
        assertEquals(BotLoadFailure.UNREACHABLE, web(ERROR_CONNECT, "net::ERR_CONNECTION_REFUSED"))
        assertEquals(BotLoadFailure.UNREACHABLE, web(ERROR_UNKNOWN, "net::ERR_ADDRESS_UNREACHABLE"))
    }

    @Test fun codeAloneStillClassifies() {
        assertEquals(BotLoadFailure.HOST_NOT_FOUND, web(ERROR_HOST_LOOKUP))
        assertEquals(BotLoadFailure.UNREACHABLE, web(ERROR_CONNECT))
        assertEquals(BotLoadFailure.UNREACHABLE, web(ERROR_IO, ""))
        assertEquals(BotLoadFailure.TIMEOUT, web(ERROR_TIMEOUT))
        assertEquals(BotLoadFailure.CERTIFICATE, web(ERROR_FAILED_SSL_HANDSHAKE))
        assertEquals(BotLoadFailure.BUSY, web(ERROR_TOO_MANY_REQUESTS))
        assertEquals(BotLoadFailure.UNKNOWN, web(ERROR_UNKNOWN, "something else"))
        assertEquals(BotLoadFailure.UNKNOWN, web(-12, null))
    }

    @Test fun noNetworkTurnsNetworkFailuresIntoOffline() {
        assertEquals(BotLoadFailure.OFFLINE, web(ERROR_HOST_LOOKUP, "net::ERR_NAME_NOT_RESOLVED", online = false))
        assertEquals(BotLoadFailure.OFFLINE, web(ERROR_CONNECT, online = false))
        assertEquals(BotLoadFailure.OFFLINE, web(ERROR_TIMEOUT, online = false))
        assertEquals(BotLoadFailure.OFFLINE, web(ERROR_UNKNOWN, online = false))
        // A certificate problem is never hidden behind "offline".
        assertEquals(BotLoadFailure.CERTIFICATE, web(ERROR_FAILED_SSL_HANDSHAKE, online = false))
        // Unknown connectivity keeps the WebView's own answer.
        assertEquals(BotLoadFailure.HOST_NOT_FOUND, web(ERROR_HOST_LOOKUP, online = null))
    }

    @Test fun lanServiceGetsTheSameWifiHint() {
        assertEquals(BotLoadFailure.LAN_UNREACHABLE, web(ERROR_CONNECT, "net::ERR_CONNECTION_REFUSED", lan = true))
        assertEquals(BotLoadFailure.LAN_UNREACHABLE, web(ERROR_TIMEOUT, lan = true))
        assertEquals(BotLoadFailure.LAN_UNREACHABLE, web(ERROR_HOST_LOOKUP, lan = true))
        assertEquals(BotLoadFailure.OFFLINE, web(ERROR_CONNECT, lan = true, online = false))
        assertEquals(BotLoadFailure.OFFLINE, web(ERROR_HOST_LOOKUP, "net::ERR_INTERNET_DISCONNECTED", lan = true))
        assertEquals(BotLoadFailure.UNKNOWN, web(ERROR_UNKNOWN, lan = true))
    }

    @Test fun onlyServerErrorsAndBusyCoverTheWebsite() {
        listOf(500, 502, 503, 504, 599).forEach { assertEquals("$it", BotLoadFailure.SERVER, BotServiceLoadErrors.fromHttpStatus(it)) }
        assertEquals(BotLoadFailure.BUSY, BotServiceLoadErrors.fromHttpStatus(429))
        // Sign-in and permission answers stay with the website's own page.
        listOf(200, 204, 301, 302, 304, 400, 401, 403, 405, 407, 409, 422, 600).forEach {
            assertNull("$it", BotServiceLoadErrors.fromHttpStatus(it))
        }
    }

    @Test fun missingPagesStayWithTheWebsite() {
        // A single-page app answers a deep link such as /c/<id> with 404 and its normal shell.
        assertNull(BotServiceLoadErrors.fromHttpStatus(404))
        assertNull(BotServiceLoadErrors.fromHttpStatus(410))
        assertNull(BotServiceLoadErrors.fromHttpStatus(404, mapOf("Content-Type" to "text/html")))
    }

    @Test fun cloudflareBrowserCheckStaysVisible() {
        assertNull(BotServiceLoadErrors.fromHttpStatus(503, mapOf("cf-mitigated" to "challenge")))
        assertNull(BotServiceLoadErrors.fromHttpStatus(503, mapOf("CF-Mitigated" to "challenge", "Server" to "cloudflare")))
        assertNull(BotServiceLoadErrors.fromHttpStatus(503, mapOf(" cf-mitigated " to " Challenge ")))
        // Only Cloudflare's 503 challenge: other 5xx, and a 503 from anyone else, still cover the page.
        assertEquals(BotLoadFailure.SERVER, BotServiceLoadErrors.fromHttpStatus(502, mapOf("Server" to "cloudflare")))
        assertEquals(BotLoadFailure.SERVER, BotServiceLoadErrors.fromHttpStatus(500, mapOf("cf-mitigated" to "challenge")))
        assertEquals(BotLoadFailure.SERVER, BotServiceLoadErrors.fromHttpStatus(503, mapOf("Server" to "nginx")))
        assertEquals(BotLoadFailure.SERVER, BotServiceLoadErrors.fromHttpStatus(503, mapOf("cf-mitigated" to " ")))
        assertEquals(BotLoadFailure.SERVER, BotServiceLoadErrors.fromHttpStatus(503, mapOf("cf-mitigated" to "other")))
        assertEquals(BotLoadFailure.SERVER, BotServiceLoadErrors.fromHttpStatus(503, emptyMap()))
        assertEquals(BotLoadFailure.SERVER, BotServiceLoadErrors.fromHttpStatus(503, null))
        assertEquals(BotLoadFailure.SERVER, BotServiceLoadErrors.fromHttpStatus(503))
    }

    @Test fun serviceBehindCloudflareProxyWithARealOutageIsCovered() {
        // Every site behind Cloudflare's proxy answers with Server: cloudflare; the service's own 503 is a real outage.
        assertEquals(BotLoadFailure.SERVER, BotServiceLoadErrors.fromHttpStatus(503, mapOf("Server" to "cloudflare")))
        assertEquals(BotLoadFailure.SERVER, BotServiceLoadErrors.fromHttpStatus(503, mapOf("server" to " Cloudflare ", "CF-RAY" to "0-TPE")))
        assertFalse(BotServiceLoadErrors.isCloudflareCheck(mapOf("Server" to "cloudflare")))
        assertTrue(BotServiceLoadErrors.isCloudflareCheck(mapOf("Server" to "cloudflare", "cf-mitigated" to "challenge")))
    }

    @Test fun certificateIsNotOverwrittenByAVagueFollowUp() {
        assertEquals(BotLoadFailure.CERTIFICATE, BotServiceLoadErrors.merge(BotLoadFailure.CERTIFICATE, BotLoadFailure.UNKNOWN))
        // A follow-up that says more replaces it; so does anything after another kind.
        assertEquals(BotLoadFailure.OFFLINE, BotServiceLoadErrors.merge(BotLoadFailure.CERTIFICATE, BotLoadFailure.OFFLINE))
        assertEquals(BotLoadFailure.CERTIFICATE, BotServiceLoadErrors.merge(BotLoadFailure.CERTIFICATE, BotLoadFailure.CERTIFICATE))
        assertEquals(BotLoadFailure.UNKNOWN, BotServiceLoadErrors.merge(BotLoadFailure.SERVER, BotLoadFailure.UNKNOWN))
        assertEquals(BotLoadFailure.UNKNOWN, BotServiceLoadErrors.merge(null, BotLoadFailure.UNKNOWN))
        assertEquals(BotLoadFailure.CERTIFICATE, BotServiceLoadErrors.merge(null, BotLoadFailure.CERTIFICATE))
    }

    // BotMainFrameFailures: page numbers are the activity's counter of main-frame starts.
    private val url = "https://bot.example/c/1"

    @Test fun errorPageGoesWhenALaterDocumentFinishes_failureAfterStart() {
        val f = BotMainFrameFailures()
        f.started(url, 1); f.failed(url, 1)
        assertFalse("the failed document itself", f.finished(url, 1))
        // The service's error page reloads itself (or Cloudflare moves on) and this time it works.
        f.started(url, 2)
        assertTrue(f.finished(url, 2))
    }

    @Test fun errorPageGoesWhenALaterDocumentFinishes_failureBeforeStart() {
        val f = BotMainFrameFailures()
        // Some WebView versions report the failure first and start the error document afterwards.
        f.failed(url, 0); f.started(url, 1)
        assertFalse(f.finished(url, 1))
        f.started(url, 2)
        assertTrue(f.finished(url, 2))
    }

    @Test fun errorPageStaysUntilTheNextDocument_failureFinishBeforeStart() {
        val f = BotMainFrameFailures()
        f.failed(url, 0)
        assertFalse(f.finished(url, 0))
        f.started(url, 1)   // the error document's late start: no finish follows
        f.started("https://bot.example/", 2)
        assertTrue(f.finished("https://bot.example/", 2))
    }

    @Test fun aLateFinishOfThePreviousPageDoesNotClear() {
        val f = BotMainFrameFailures()
        f.started("https://bot.example/a", 1)
        f.failed(url, 1)                                      // the next address failed before its start
        assertFalse(f.finished("https://bot.example/a", 1))   // the aborted previous page
        f.started(url, 2)                                     // the failed address's error document
        assertFalse(f.finished(url, 2))
        assertFalse("an older page never clears", f.finished("https://bot.example/a", 0))
        f.started(url, 3)
        assertTrue(f.finished(url, 3))
    }

    @Test fun aRenewedFailureKeepsThePage() {
        val f = BotMainFrameFailures()
        f.started(url, 1); f.failed(url, 1); assertFalse(f.finished(url, 1))
        f.started(url, 2); f.failed(url, 2)
        assertFalse(f.finished(url, 2))
        f.started(url, 3)
        assertTrue(f.finished(url, 3))
    }

    // A pairing link: WebResourceRequest.url drops the #fragment, onPageStarted keeps it.
    private val pairRequest = "https://bot.example/pair"
    private val pairStarted = "https://bot.example/pair#code=ONE-TIME"

    @Test fun pairingLinkWithFragment_failureBeforeStart() {
        val f = BotMainFrameFailures()
        f.failed(pairRequest, 0)
        f.started(pairStarted, 1)   // the error document of the failed pairing link
        assertFalse("the error document must not clear the page", f.finished(pairStarted, 1))
        f.started("https://bot.example/", 2)
        assertTrue(f.finished("https://bot.example/", 2))
    }

    @Test fun pairingLinkWithFragment_failureAfterStart() {
        val f = BotMainFrameFailures()
        f.started(pairStarted, 1); f.failed(pairRequest, 1)
        assertFalse(f.finished(pairStarted, 1))
        // Recognised as the failed document (fragment ignored), so the next start is a new document.
        f.started("https://bot.example/", 2)
        assertTrue(f.finished("https://bot.example/", 2))
    }

    @Test fun pairingLinkWithFragment_previousPageFinishesLate() {
        val f = BotMainFrameFailures()
        f.started("https://bot.example/a", 1)
        f.failed(pairRequest, 1)
        assertFalse(f.finished("https://bot.example/a", 1))
        f.started(pairStarted, 2)
        assertFalse(f.finished(pairStarted, 2))
        f.started("https://bot.example/", 3)
        assertTrue(f.finished("https://bot.example/", 3))
    }

    @Test fun unmatchedErrorDocumentAddressKeepsThePageCovered() {
        val f = BotMainFrameFailures()
        // The failure came first; the next start is taken as its error document whatever address it reports.
        f.failed("https://bot.example/c/1", 0)
        f.started("data:text/html,chromewebdata", 1)
        assertFalse(f.finished("data:text/html,chromewebdata", 1))
        f.started("https://bot.example/c/1", 2)
        assertTrue(f.finished("https://bot.example/c/1", 2))
    }

    @Test fun unknownFailedAddressKeepsThePageCovered() {
        val f = BotMainFrameFailures()
        f.failed(null, 0)
        f.started(url, 1)
        assertFalse(f.finished(url, 1))
        f.started(url, 2)
        assertTrue(f.finished(url, 2))
    }

    // Reloading the same address (Retry: reset() then reloadPage's navigating(); a parked page loaded again: navigating()).
    // Review 2026-12-27, fourth round: reset() used to keep the last start, so a failure of the reload reported before the
    // reload's own start was taken for the earlier document.
    private val errorDocument = "data:text/html,chromewebdata"

    @Test fun sameAddressReload_failureBeforeStart() {
        val f = BotMainFrameFailures()
        f.started(url, 1); f.failed(url, 1); assertFalse(f.finished(url, 1))
        f.reset(); f.navigating()                 // Retry
        f.failed(url, 1)                          // the reload's failure, before its start
        f.started(errorDocument, 2)               // its error document, under another address
        assertFalse("the reload's error document must not clear the page", f.finished(errorDocument, 2))
        f.started(url, 3)
        assertTrue(f.finished(url, 3))
    }

    @Test fun sameAddressReload_failureBeforeStart_errorDocumentKeepsTheAddress() {
        val f = BotMainFrameFailures()
        f.started(url, 1); f.failed(url, 1); assertFalse(f.finished(url, 1))
        f.reset(); f.navigating()
        f.failed(url, 1); f.started(url, 2)
        assertFalse(f.finished(url, 2))
        f.started(url, 3)
        assertTrue(f.finished(url, 3))
    }

    @Test fun sameAddressReload_failureBeforeStart_resetAlone() {
        // Retry with no WebView left builds a new one (no reloadPage): reset() alone forgets the last start.
        val f = BotMainFrameFailures()
        f.started(url, 1); f.failed(url, 1); assertFalse(f.finished(url, 1))
        f.reset()
        f.failed(url, 1); f.started(errorDocument, 2)
        assertFalse(f.finished(errorDocument, 2))
    }

    @Test fun sameAddressReload_parkedPage_failureBeforeStart() {
        // Switching back to a parked page that failed while out of sight: navigating() before its reload.
        val f = BotMainFrameFailures()
        f.started(url, 4); assertTrue(f.finished(url, 4))
        f.navigating()
        f.failed(url, 4); f.started(errorDocument, 5)
        assertFalse(f.finished(errorDocument, 5))
        f.started(url, 6)
        assertTrue(f.finished(url, 6))
    }

    @Test fun sameAddressReload_failureAfterStart() {
        val f = BotMainFrameFailures()
        f.started(url, 1); f.failed(url, 1); assertFalse(f.finished(url, 1))
        f.reset(); f.navigating()
        f.started(url, 2); f.failed(url, 2)       // the reload started, then failed: it is that document
        assertFalse(f.finished(url, 2))
        f.started(url, 3)                         // the service's page reloads itself and works
        assertTrue(f.finished(url, 3))
    }

    @Test fun sameAddressReload_succeedsAndClears() {
        // The error page still shown while the page is loaded again (navigating() without reset()): a reload that works clears it.
        val f = BotMainFrameFailures()
        f.started(url, 1); f.failed(url, 1); assertFalse(f.finished(url, 1))
        f.navigating()
        f.started(url, 2)
        assertTrue(f.finished(url, 2))
        // The same after a failure that came before its start.
        val g = BotMainFrameFailures()
        g.failed(url, 0); g.started(url, 1); assertFalse(g.finished(url, 1))
        g.navigating()
        g.started(url, 2)
        assertTrue(g.finished(url, 2))
        // And through Retry (reset(), then navigating()).
        val h = BotMainFrameFailures()
        h.started(url, 1); h.failed(url, 1); assertFalse(h.finished(url, 1))
        h.reset(); h.navigating()
        h.started(url, 2)
        assertTrue(h.finished(url, 2))
    }

    @Test fun pairingPageReopensServiceAddress_unaffected() {
        // reloadPage on a page that came from a pairing link loads the service's address instead (navigating() first).
        val f = BotMainFrameFailures()
        f.started(pairStarted, 1); assertTrue(f.finished(pairStarted, 1))
        f.navigating()
        f.failed("https://bot.example/", 1)      // the service's address failed before its start
        f.started("https://bot.example/", 2)
        assertFalse(f.finished("https://bot.example/", 2))
        f.started("https://bot.example/", 3)
        assertTrue(f.finished("https://bot.example/", 3))
        // And when it works the page is there.
        val g = BotMainFrameFailures()
        g.started(pairStarted, 1); g.finished(pairStarted, 1)
        g.navigating()
        g.started("https://bot.example/", 2)
        assertTrue(g.finished("https://bot.example/", 2))
    }

    // The website reloads the same address itself (location.reload, a 5xx page that refreshes itself): the activity does not
    // know, so navigating() is not called. Review 2026-12-27, fifth round: a failure of that reload reported before its own
    // start was taken for the earlier, already finished document, and its error document then cleared the page.

    @Test fun websiteReloadsSameAddress_failureBeforeStart_errorDocumentUnderAnotherAddress() {
        val f = BotMainFrameFailures()
        f.started(url, 1); assertTrue(f.finished(url, 1))
        f.failed(url, 1)                          // the reload's failure, before its start; page 1 has finished
        f.started(errorDocument, 2)               // its error document, under another address
        assertFalse("the reload's error document must not clear the page", f.finished(errorDocument, 2))
        f.started(url, 3)
        assertTrue(f.finished(url, 3))
    }

    @Test fun websiteReloadsSameAddress_failureBeforeStart_errorDocumentKeepsTheAddress() {
        val f = BotMainFrameFailures()
        f.started(url, 1); assertTrue(f.finished(url, 1))
        f.failed(url, 1); f.started(url, 2)
        assertFalse(f.finished(url, 2))
        f.started(url, 3)
        assertTrue(f.finished(url, 3))
    }

    @Test fun serviceErrorPageRefreshesItself_failsAgainBeforeStart() {
        // A 5xx page shown under the error page refreshes itself while the server is still down.
        val f = BotMainFrameFailures()
        f.started(url, 1); f.failed(url, 1); assertFalse(f.finished(url, 1))
        f.failed(url, 1)                          // the refresh failed before its start
        f.started(errorDocument, 2)
        assertFalse(f.finished(errorDocument, 2))
        f.started(url, 3)                         // the next refresh works
        assertTrue(f.finished(url, 3))
    }

    @Test fun failureOfAPageStillLoadingIsStillItsOwn() {
        val f = BotMainFrameFailures()
        f.started(url, 1)
        assertTrue(f.finished("https://bot.example/a", 1))   // a late finish of the previous page: page 1 is still loading
        f.failed(url, 1)                                     // page 1's own failure
        // The failure is page 1's, so the next document is a new one and clears the page when it finishes.
        f.started("https://bot.example/b", 2)
        assertTrue(f.finished("https://bot.example/b", 2))
        // Without the late finish as well.
        val g = BotMainFrameFailures()
        g.started(pairStarted, 1); g.failed(pairRequest, 1)
        g.started("https://bot.example/", 2)
        assertTrue(g.finished("https://bot.example/", 2))
    }

    @Test fun websiteReloadThatWorksStillClears() {
        val f = BotMainFrameFailures()
        f.started(url, 1); f.failed(url, 1); assertFalse(f.finished(url, 1))
        f.started(url, 2)                         // the website reloads itself, this time it works
        assertTrue(f.finished(url, 2))
        // A reload that fails after its own start is still that document.
        val g = BotMainFrameFailures()
        g.started(url, 1); assertTrue(g.finished(url, 1))
        g.started(url, 2); g.failed(url, 2); assertFalse(g.finished(url, 2))
        g.started(url, 3)
        assertTrue(g.finished(url, 3))
    }

    @Test fun normalizeComparesOnlyWhatIdentifiesTheDocument() {
        val n = { u: String? -> BotMainFrameFailures.normalize(u) }
        assertEquals("https://bot.example/pair", n("https://bot.example/pair#code=SECRET"))
        assertEquals(n("https://bot.example"), n("https://bot.example/"))
        assertEquals(n("https://bot.example/c/1"), n("https://bot.example/c/1/"))
        assertEquals(n("https://bot.example/?a=1"), n("https://bot.example?a=1"))
        assertEquals(n("https://bot.example/c/1"), n("HTTPS://Bot.Example:443/c/1#x"))
        assertEquals(n("http://bot.local/"), n("http://bot.local:80"))
        assertNotEquals(n("http://bot.local:8768"), n("http://bot.local"))
        assertNotEquals(n("https://bot.example/c/1"), n("https://bot.example/C/1"))
        assertNotEquals(n("https://bot.example/?a=1"), n("https://bot.example/?a=2"))
        listOf(null, "", "  ", "#only").forEach { assertNull("$it", n(it)) }
    }

    @Test fun nothingFailedOrResetMeansNothingToKeep() {
        val f = BotMainFrameFailures()
        assertTrue(f.finished(url, 1))
        f.failed(url, 2)
        f.reset()
        assertTrue(f.finished(url, 2))
        assertTrue(f.finished(null, 0))
    }

    @Test fun hostOnlyNeverPathQueryFragmentOrCredentials() {
        assertEquals("bot.example", BotServiceLoadErrors.hostOf("https://bot.example"))
        assertEquals("bot.example", BotServiceLoadErrors.hostOf("https://bot.example:8443/pair?code=SECRET#token=SECRET"))
        assertEquals("bot.example", BotServiceLoadErrors.hostOf("https://user:SECRET@bot.example/"))
        assertEquals("bot.local", BotServiceLoadErrors.hostOf("http://bot.local:8768"))
        listOf(null, "", "not a url", "javascript:alert(1)", "https:///path?code=SECRET").forEach {
            assertEquals("$it", "", BotServiceLoadErrors.hostOf(it))
        }
        listOf("https://bot.example/pair?code=SECRET", "https://bot.example/#code=SECRET").forEach {
            assertFalse(BotServiceLoadErrors.hostOf(it).contains("SECRET"))
        }
    }

    @Test fun statusCodeIsKeptOnlyWhereThePageShowsIt() {
        assertEquals(BotServiceLoadError(BotLoadFailure.SERVER, "bot.example", 503),
            BotServiceLoadErrors.of(BotLoadFailure.SERVER, "https://bot.example", 503))
        assertEquals(BotServiceLoadError(BotLoadFailure.BUSY, "bot.example", null),
            BotServiceLoadErrors.of(BotLoadFailure.BUSY, "https://bot.example", 429))
        assertEquals(BotServiceLoadError(BotLoadFailure.CERTIFICATE, "bot.example", null),
            BotServiceLoadErrors.of(BotLoadFailure.CERTIFICATE, "https://bot.example"))
    }
}
