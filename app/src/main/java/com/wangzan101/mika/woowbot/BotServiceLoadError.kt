package com.wangzan101.mika.woowbot

/**
 * Owner 2026-12-25: a service that cannot open shows a woowtechbot-style error page (retry, use the local assistant,
 * services) instead of a one-line message. Only a failure of the main frame gets the page; sub-resources never cover the
 * website. The page names the host only, never the full address (a pairing link carries a one-time code), and never offers
 * to continue past a certificate error.
 *
 * Pure Kotlin so the mapping is unit-tested without Android (BotServiceLoadErrorTest).
 */
internal enum class BotLoadFailure {
    /** The phone has no network at all. */
    OFFLINE,
    /** DNS: the host name does not exist or could not be looked up. */
    HOST_NOT_FOUND,
    /** A trusted-LAN HTTP service did not answer: wrong Wi-Fi or the service is off. */
    LAN_UNREACHABLE,
    /** Connection refused or reset: the server is down or restarting. */
    UNREACHABLE,
    TIMEOUT,
    /** TLS: the certificate could not be verified. The connection stays blocked. */
    CERTIFICATE,
    /** HTTP 5xx on the main frame. */
    SERVER,
    /** HTTP 404 or 410 on the main frame. */
    NOT_FOUND,
    /** HTTP 429 or WebView's too-many-requests. */
    BUSY,
    /** The page's renderer went away. */
    PAGE_CRASHED,
    UNKNOWN,
}

/** What the error page shows: the kind, the host only (no path, query or fragment) and the HTTP status when there is one. */
internal data class BotServiceLoadError(val kind: BotLoadFailure, val host: String, val httpStatus: Int? = null)

internal object BotServiceLoadErrors {
    // android.webkit.WebViewClient.ERROR_* values, repeated here so the mapping runs in plain JVM tests.
    const val ERROR_UNKNOWN = -1
    const val ERROR_HOST_LOOKUP = -2
    const val ERROR_CONNECT = -6
    const val ERROR_IO = -7
    const val ERROR_TIMEOUT = -8
    const val ERROR_FAILED_SSL_HANDSHAKE = -11
    const val ERROR_TOO_MANY_REQUESTS = -15

    private val networkKinds = setOf(BotLoadFailure.HOST_NOT_FOUND, BotLoadFailure.UNREACHABLE, BotLoadFailure.TIMEOUT)

    /**
     * Maps [android.webkit.WebViewClient.onReceivedError] for the main frame. [description] is Chromium's net error name
     * ("net::ERR_NAME_NOT_RESOLVED"); it is only matched, never shown. [online] is false when Android reports no network
     * that can reach the internet, null when unknown. [lanService] is a trusted-LAN HTTP service.
     */
    fun fromWebError(code: Int, description: String?, online: Boolean?, lanService: Boolean): BotLoadFailure {
        val net = description.orEmpty().uppercase()
        val raw = when {
            "ERR_INTERNET_DISCONNECTED" in net -> BotLoadFailure.OFFLINE
            "ERR_NAME_NOT_RESOLVED" in net || "ERR_NAME_RESOLUTION_FAILED" in net -> BotLoadFailure.HOST_NOT_FOUND
            "ERR_CERT_" in net || "ERR_SSL_" in net || "ERR_BAD_SSL" in net -> BotLoadFailure.CERTIFICATE
            "TIMED_OUT" in net -> BotLoadFailure.TIMEOUT
            "ERR_CONNECTION_REFUSED" in net || "ERR_CONNECTION_RESET" in net || "ERR_CONNECTION_CLOSED" in net ||
                "ERR_CONNECTION_FAILED" in net || "ERR_ADDRESS_UNREACHABLE" in net || "ERR_EMPTY_RESPONSE" in net -> BotLoadFailure.UNREACHABLE
            else -> when (code) {
                ERROR_HOST_LOOKUP -> BotLoadFailure.HOST_NOT_FOUND
                ERROR_CONNECT, ERROR_IO -> BotLoadFailure.UNREACHABLE
                ERROR_TIMEOUT -> BotLoadFailure.TIMEOUT
                ERROR_FAILED_SSL_HANDSHAKE -> BotLoadFailure.CERTIFICATE
                ERROR_TOO_MANY_REQUESTS -> BotLoadFailure.BUSY
                else -> BotLoadFailure.UNKNOWN
            }
        }
        if (online == false && (raw in networkKinds || raw == BotLoadFailure.UNKNOWN)) return BotLoadFailure.OFFLINE
        if (lanService && raw in networkKinds) return BotLoadFailure.LAN_UNREACHABLE
        return raw
    }

    /**
     * Maps [android.webkit.WebViewClient.onReceivedHttpError] for the main frame; null keeps the website's own page. 401, 403
     * and other 4xx stay with the website (a sign-in page may answer 401), as before this page existed only 5xx was treated.
     */
    fun fromHttpStatus(status: Int): BotLoadFailure? = when (status) {
        in 500..599 -> BotLoadFailure.SERVER
        404, 410 -> BotLoadFailure.NOT_FOUND
        429 -> BotLoadFailure.BUSY
        else -> null
    }

    /** The status code is shown for these kinds only. */
    fun showsStatus(kind: BotLoadFailure): Boolean = kind == BotLoadFailure.SERVER || kind == BotLoadFailure.NOT_FOUND

    /**
     * The host to show: never the path, query, fragment, user info or port. A pairing URL's one-time code is in its query or
     * fragment, so it can never reach the page. Empty when the address cannot be read.
     */
    fun hostOf(url: String?): String = runCatching {
        val host = java.net.URI(url ?: return "").host ?: return ""
        host.takeIf { it.length <= 253 && it.none { ch -> ch.isWhitespace() || ch == '@' || ch == '/' } }.orEmpty()
    }.getOrDefault("")

    fun of(kind: BotLoadFailure, origin: String, httpStatus: Int? = null) =
        BotServiceLoadError(kind, hostOf(origin), httpStatus?.takeIf { showsStatus(kind) })
}
