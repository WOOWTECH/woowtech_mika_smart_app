package com.wangzan101.mika.woowbot

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

/** Only assistant text is presented. Reasoning and unrelated runtime frames stay out of the chat. */
internal object BotLiveReply {
    data class Item(val thread: String, val item: String, val text: String)

    fun update(previous: List<Item>, raw: String): List<Item> {
        val frame = runCatching { Json.parseToJsonElement(raw) as? JsonObject }.getOrNull() ?: return previous
        if (frame.string("kind") != "runtime") return previous
        val event = frame["event"] as? JsonObject ?: return previous
        val thread = event.string("threadId") ?: return previous
        val item = event.string("itemId") ?: event.string("turnId") ?: return previous
        val type = event.string("type")
        val old = previous.firstOrNull { it.thread == thread && it.item == item }
        val text = when {
            type == "content.delta" && event.string("streamKind") == "assistant_text" ->
                ((old?.text ?: "") + (event.string("delta") ?: return previous)).takeLast(64 * 1024)
            type == "item.completed" && event.string("itemType") == "assistant_text" ->
                (event.string("text") ?: return previous).takeLast(64 * 1024)
            else -> return previous
        }
        return (previous.filterNot { it.thread == thread && it.item == item } + Item(thread, item, text)).takeLast(32)
    }

    private fun JsonObject.string(key: String): String? = (this[key] as? JsonPrimitive)?.contentOrNull
}
