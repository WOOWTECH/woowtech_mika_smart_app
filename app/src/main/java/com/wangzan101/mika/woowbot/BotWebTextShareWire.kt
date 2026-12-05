package com.wangzan101.mika.woowbot

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull

/** Explicit, experimental protocol; it is not the standard navigator.share interface. */
internal object BotWebTextShareWire {
    private const val MAX_WIRE = 65_536
    private val ID = Regex("[A-Za-z0-9_-]{1,64}")
    sealed interface Message {
        val id: String
        data class Request(override val id: String, val payload: BotWebTextShareController.Payload) : Message
        data class Cancel(override val id: String) : Message
    }
    fun decode(data: String): Message? {
        if (data.length > MAX_WIRE || data.toByteArray(Charsets.UTF_8).size > MAX_WIRE) return null
        val obj = runCatching { Json.parseToJsonElement(data) as? JsonObject }.getOrNull() ?: return null
        val version = obj["v"] as? JsonPrimitive ?: return null
        if (version.isString || version.intOrNull != 1) return null
        fun str(key: String): String? = (obj[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
        val id = str("id")?.takeIf { ID.matches(it) } ?: return null
        return when (str("op")) {
            "cancel" -> if (obj.keys == setOf("v", "id", "op")) Message.Cancel(id) else null
            "share" -> {
                if (obj.keys.any { it !in setOf("v", "id", "op", "text", "url") }) return null
                if (("text" in obj && str("text") == null) || ("url" in obj && str("url") == null)) return null
                val payload = BotWebTextShareController.Payload(str("text"), str("url"))
                if (BotWebTextShareController.valid(payload)) Message.Request(id, payload) else null
            }
            else -> null
        }
    }
}
