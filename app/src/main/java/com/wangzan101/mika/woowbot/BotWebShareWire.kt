package com.wangzan101.mika.woowbot

import kotlinx.serialization.json.*

internal object BotWebShareWire {
    val idPattern = Regex("[A-Za-z0-9_-]{1,64}")
    fun objectFrom(raw: String): JsonObject? = if (raw.length > BotWebSharePolicy.MAX_WIRE_CHARS) null else
        runCatching { Json.parseToJsonElement(raw) as? JsonObject }.getOrNull()
    fun str(o: JsonObject, key: String): String? = (o[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
    fun int(o: JsonObject, key: String): Int? = (o[key] as? JsonPrimitive)?.takeUnless { it.isString }?.intOrNull
    fun bool(o: JsonObject, key: String): Boolean? = (o[key] as? JsonPrimitive)?.takeUnless { it.isString }?.booleanOrNull
    fun payload(o: JsonObject): BotWebSharePolicy.Payload? = runCatching {
        require(o.keys.all { it in setOf("title", "text", "url", "files") })
        fun optional(key: String): String? = if (key in o) requireNotNull(str(o, key)) else null
        val files = if ("files" in o) (o["files"] as JsonArray).also { require(it.size <= BotWebSharePolicy.MAX_FILES) }.map {
            val f = it as JsonObject
            require(f.keys == setOf("name", "type", "size"))
            BotWebSharePolicy.File(requireNotNull(str(f, "name")), requireNotNull(str(f, "type")), requireNotNull(int(f, "size")))
        } else emptyList()
        BotWebSharePolicy.Payload(optional("title"), optional("text"), optional("url"), files).also { require(BotWebSharePolicy.valid(it)) }
    }.getOrNull()
    fun reply(op: String, epoch: String, id: String? = null, seq: Int? = null, error: String? = null): String = buildJsonObject {
        put("op", op); put("epoch", epoch)
        id?.let { put("id", it) }; seq?.let { put("seq", it) }; error?.let { put("error", it) }
    }.toString()
}
