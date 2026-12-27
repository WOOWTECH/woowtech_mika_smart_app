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
    /** HTTP 5xx on the main frame (not Cloudflare's 503 challenge). */
    SERVER,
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
     * Maps [android.webkit.WebViewClient.onReceivedHttpError] for the main frame; null keeps the website's own page.
     * - 401, 403 and other 4xx stay with the website (a sign-in page may answer 401).
     * - 404 and 410 stay too (review 2026-12-27): a single-page app may answer a deep link (/c/<id>) with 404 and its normal
     *   shell, which then shows the chat. Covering it would hide a working page.
     * - A 503 with cf-mitigated: challenge in [headers] is Cloudflare's browser check: the page passes it by itself and moves
     *   on, so it stays visible. [headers] are the response headers; names and the value are matched without case.
     *   Server: cloudflare alone is not enough (review 2026-12-27): every site behind Cloudflare's proxy sends it, so a real
     *   503 from the service would never get the error page.
     */
    fun fromHttpStatus(status: Int, headers: Map<String, String>? = null): BotLoadFailure? = when (status) {
        503 -> if (isCloudflareCheck(headers)) null else BotLoadFailure.SERVER
        in 500..599 -> BotLoadFailure.SERVER
        429 -> BotLoadFailure.BUSY
        else -> null
    }

    /** Cloudflare's challenge page: a cf-mitigated header whose value is challenge. Nothing else counts. */
    fun isCloudflareCheck(headers: Map<String, String>?): Boolean = headers.orEmpty().any { (name, value) ->
        name.trim().equals("cf-mitigated", ignoreCase = true) && value.trim().equals("challenge", ignoreCase = true)
    }

    /**
     * The kind to show when the main frame reports [next] while the page shows [previous]. A blocked certificate stays a
     * certificate error: after the SSL error is cancelled, WebView may also report the same load with a vague code.
     */
    fun merge(previous: BotLoadFailure?, next: BotLoadFailure): BotLoadFailure =
        if (previous == BotLoadFailure.CERTIFICATE && next == BotLoadFailure.UNKNOWN) previous else next

    /** The status code is shown for these kinds only. */
    fun showsStatus(kind: BotLoadFailure): Boolean = kind == BotLoadFailure.SERVER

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

/**
 * When the error page may go by itself (review 2026-12-27): once a later main-frame document of the shown WebView finishes
 * without a failure of its own, e.g. a service's 5xx page that reloads itself after the server is back. Without this the page
 * kept covering a working website until Retry.
 *
 * The order of WebView's callbacks for a failed load is not the same everywhere: the failure may be reported before or after
 * onPageStarted of the error document, and the two may not carry the same address string (WebResourceRequest.url has no
 * #fragment, onPageStarted keeps it: a pairing link origin/pair#code=...). Addresses are therefore compared after [normalize],
 * and when it is still unclear the tracker keeps the page covered (Retry always works):
 * - A failure that does not belong to the document started last (its start is still to come) counts the next start after it
 *   as the failed document, whatever its address. Only a document started after that one can clear the page.
 * - A failure of the document started last (same address, same page number) is that document, but only while it has not
 *   finished (review 2026-12-27, fifth round). Once it has finished, a failure of the same address belongs to a new load
 *   whose start is still to come (the website reloading itself: location.reload, a 5xx page that refreshes itself), so it
 *   waits for the next start like any other unplaced failure. Otherwise that load's error document, when it reports another
 *   address (data:..., chromewebdata), did not count as the failed document and cleared the page early.
 * - Later starts of the failed address are counted as the failed document too, until it has finished once.
 * - A load the activity starts itself (Retry, a parked page loaded again) calls [navigating] first, and [reset] does the
 *   same (review 2026-12-27, fourth round): the start before it no longer says which document a failure belongs to.
 *   Otherwise a reload of the same address whose failure comes before its own start looked like a failure of the earlier
 *   document, and an error document that reports another address (data:..., chromewebdata) then cleared the page early.
 *   The activity also calls [navigating] whenever the shown WebView changes (a parked page shown again, a new WebView;
 *   fifth round): the last start belonged to the other WebView. This covers the activity's own loads only; a reload the
 *   website starts itself is placed by the finished rule above.
 *
 * Pure Kotlin for BotServiceLoadErrorTest; page numbers are the activity's main-frame page counter. Addresses are kept in
 * memory only and never shown.
 */
internal class BotMainFrameFailures {
    private var active = false
    private var url: String? = null
    private var page = -1
    /** The failed document has finished: later starts are new documents. */
    private var settled = false
    /** The failure came before its document's start: the next start is the failed document, whatever its address. */
    private var awaitingStart = false
    /** [page] was moved to a start after the failure: the document finishing on it is the failed one, whatever its address. */
    private var advanced = false
    private var lastStartedUrl: String? = null
    private var lastStartedPage = -1
    /** The document started last has finished: a failure reported now is of a load whose start is still to come. */
    private var lastStartedFinished = false

    /** The main frame of [failedUrl] failed while the counter was [atPage]. */
    fun failed(failedUrl: String?, atPage: Int) {
        val failed = normalize(failedUrl)
        val ofLastStarted = failed != null && atPage == lastStartedPage && failed == lastStartedUrl && !lastStartedFinished
        active = true; url = failed; page = atPage; settled = false; advanced = false; awaitingStart = !ofLastStarted
    }

    /** onPageStarted; [atPage] is the counter after this start. */
    fun started(startedUrl: String?, atPage: Int) {
        val started = normalize(startedUrl)
        lastStartedUrl = started; lastStartedPage = atPage; lastStartedFinished = false
        if (!active || settled) return
        if (awaitingStart || (started != null && started == url)) { page = atPage; advanced = true }
        awaitingStart = false
    }

    /** onPageFinished; true when this document had no failure of its own, so a shown error page can go. */
    fun finished(finishedUrl: String?, atPage: Int): Boolean {
        val finishedDoc = normalize(finishedUrl)
        // Only a finish of the document started last, by address too: [atPage] is the counter now, so a late finish of an
        // older page carries the same number. When unsure the document counts as still loading (its failure stays its own).
        if (atPage == lastStartedPage && finishedDoc != null && finishedDoc == lastStartedUrl) lastStartedFinished = true
        if (!active) return true
        if (atPage == page && (advanced || (url != null && finishedDoc == url))) settled = true
        return atPage > page
    }

    /**
     * Forget the last start. The activity calls this when it starts a main-frame load of its own (reload, retry, the
     * service's address after a pairing link) and whenever the shown WebView changes (a parked page shown again, a new
     * WebView), so a failure reported before the next start waits for that start instead of being taken for the earlier
     * document of the same address. A failure that cannot be placed keeps the page covered.
     */
    fun navigating() { lastStartedUrl = null; lastStartedPage = -1; lastStartedFinished = false }

    /** The error page went (Retry, another service, Back...): nothing failed, and the last start is forgotten as well. */
    fun reset() {
        active = false; url = null; page = -1; settled = false; awaitingStart = false; advanced = false
        navigating()
    }

    companion object {
        private val defaultPort = Regex("^(https://[^/:]+):443$|^(http://[^/:]+):80$")

        /**
         * The address for comparing only: no #fragment, scheme and host without case, no default port, no trailing slash
         * on the path (https://bot.example/ and https://bot.example are the same). Null when blank.
         */
        fun normalize(url: String?): String? {
            val noFragment = url?.trim()?.substringBefore('#')?.takeIf { it.isNotEmpty() } ?: return null
            val queryAt = noFragment.indexOf('?')
            val query = if (queryAt < 0) "" else noFragment.substring(queryAt)
            var base = if (queryAt < 0) noFragment else noFragment.substring(0, queryAt)
            val schemeEnd = base.indexOf("://")
            if (schemeEnd > 0) {
                val pathAt = base.indexOf('/', schemeEnd + 3).let { if (it < 0) base.length else it }
                var authority = base.substring(0, pathAt).lowercase()
                defaultPort.matchEntire(authority)?.let { m -> authority = m.groupValues[1].ifEmpty { m.groupValues[2] } }
                base = authority + base.substring(pathAt)
            }
            return (base.trimEnd('/') + query).takeIf { it.isNotEmpty() }
        }
    }
}
