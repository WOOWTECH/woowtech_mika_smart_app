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

    @Test fun onlyServerErrorsAndMissingPagesCoverTheWebsite() {
        listOf(500, 502, 503, 504, 599).forEach { assertEquals("$it", BotLoadFailure.SERVER, BotServiceLoadErrors.fromHttpStatus(it)) }
        assertEquals(BotLoadFailure.NOT_FOUND, BotServiceLoadErrors.fromHttpStatus(404))
        assertEquals(BotLoadFailure.NOT_FOUND, BotServiceLoadErrors.fromHttpStatus(410))
        assertEquals(BotLoadFailure.BUSY, BotServiceLoadErrors.fromHttpStatus(429))
        // Sign-in and permission answers stay with the website's own page.
        listOf(200, 204, 301, 302, 304, 400, 401, 403, 405, 407, 409, 422, 600).forEach {
            assertNull("$it", BotServiceLoadErrors.fromHttpStatus(it))
        }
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
        assertEquals(BotServiceLoadError(BotLoadFailure.NOT_FOUND, "bot.example", 404),
            BotServiceLoadErrors.of(BotLoadFailure.NOT_FOUND, "https://bot.example", 404))
        assertEquals(BotServiceLoadError(BotLoadFailure.BUSY, "bot.example", null),
            BotServiceLoadErrors.of(BotLoadFailure.BUSY, "https://bot.example", 429))
        assertEquals(BotServiceLoadError(BotLoadFailure.CERTIFICATE, "bot.example", null),
            BotServiceLoadErrors.of(BotLoadFailure.CERTIFICATE, "https://bot.example"))
    }
}
