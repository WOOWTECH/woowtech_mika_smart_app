package com.wangzan101.mika.woowbot

import java.net.URI
import java.net.URLDecoder
import java.util.UUID

/** Parses a fresh invitation without redeeming it. Its address is shown before the user opens it. */
internal object BotWebPairing {
    /** Fail closed on malformed history URLs; even an empty pairing route is not restorable. */
    fun isPairingRoute(url: String): Boolean =
        runCatching { URI(url).path?.trimEnd('/') == "/pair" }.getOrDefault(true)

    fun origin(raw: String): BotOrigin {
        require(raw.length in 1..BotOrigin.MAX_URL && raw.none { it.isWhitespace() || it.isISOControl() || it == '\\' })
        val uri = URI(raw)
        val address = when (uri.scheme) {
            "https" -> "https://${uri.rawAuthority}"
            "openmausbot" -> {
                val fields = requireNotNull(uri.rawQuery).split('&').map {
                    require('=' in it)
                    it.substringBefore('=') to it.substringAfter('=')
                }
                require(fields.count { it.first == "address" } == 1)
                URLDecoder.decode(fields.single { it.first == "address" }.second, "UTF-8")
            }
            else -> throw IllegalArgumentException()
        }
        val origin = BotOrigin.parse(address)
        BotPairingQr.validate(raw, origin)
        return origin
    }
}

/** Only an opaque ticket crosses the Activity boundary; consumption removes the secret before loadUrl. */
internal object BotWebPairingHandoff {
    private data class Pending(val serviceId: String, val url: String)
    private val pending = mutableMapOf<String, Pending>()
    @Synchronized fun put(serviceId: String, url: String): String {
        pending.clear()
        val ticket = UUID.randomUUID().toString()
        pending[ticket] = Pending(serviceId, url)
        return ticket
    }
    @Synchronized fun take(ticket: String?, serviceId: String?): String? {
        val entry = ticket?.let { pending.remove(it) } ?: return null
        return entry.url.takeIf { entry.serviceId == serviceId }
    }
    @Synchronized fun discard(ticket: String) { pending.remove(ticket) }
}
