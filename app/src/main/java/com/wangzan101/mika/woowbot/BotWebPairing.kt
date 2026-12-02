package com.wangzan101.mika.woowbot

import java.net.URI
import java.net.URLDecoder

/** Only an origin and its website's validated fragment. Never serialize or log this object. */
internal class BotWebPairing private constructor(val origin: String, private val target: String) {
    override fun toString() = "BotWebPairing([redacted])"
    fun targetFor(origin: BotOrigin): String = BotPairingQr.validate(target, origin)

    companion object {
        fun link(raw: String): BotWebPairing {
            require(raw.length in 1..BotOrigin.MAX_URL && raw.none { it.isWhitespace() || it.isISOControl() || it == '\\' })
            val uri = URI(raw)
            val address = when (uri.scheme) {
                "https" -> "https://${uri.rawAuthority}"
                "openmausbot" -> {
                    val parts = requireNotNull(uri.rawQuery).split('&').map {
                        require('=' in it)
                        it.substringBefore('=') to it.substringAfter('=')
                    }
                    require(parts.count { it.first == "address" } == 1)
                    URLDecoder.decode(parts.single { it.first == "address" }.second, "UTF-8")
                }
                else -> error("Unsupported pairing link")
            }
            val origin = BotOrigin.parse(address)
            return BotWebPairing(origin.value, BotPairingQr.validate(raw, origin))
        }
        fun manual(address: String, code: String): BotWebPairing {
            val origin = BotOrigin.parse(address.trim())
            val target = origin.value + "/pair#code=" + code.trim()
            return BotWebPairing(origin.value, BotPairingQr.validate(target, origin))
        }
    }
}

/** In-process, single-consumer handoff: no code in Intent, saved state, preferences or logs. */
internal object BotWebPairingHandoff {
    private var pending: Pair<String, BotWebPairing>? = null
    @Synchronized fun put(serviceId: String, pairing: BotWebPairing) { pending = serviceId to pairing }
    @Synchronized fun clear() { pending = null }
    @Synchronized fun take(serviceId: String): BotWebPairing? {
        val current = pending
        pending = null
        return current?.takeIf { it.first == serviceId }?.second
    }
}
