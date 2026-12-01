package com.wangzan101.mika.woowbot

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.util.concurrent.CompletionStage

/** Single-operation control for the unwired WebView candidate. Null means malformed arguments. */
internal object BotNativeWorkspaceCancel {
    internal fun requestId(args: JsonObject?): String? {
        val requestId = args?.get("requestId") as? JsonPrimitive ?: return null
        if (!requestId.isString || !ID.matches(requestId.content)) return null
        return requestId.content
    }
    private val ID = Regex("[A-Za-z0-9_-]{1,64}")

    fun apply(gate: BotNativeWorkspaceGate, view: Any, source: String, mainFrame: Boolean,
        binding: BotNativeWorkspaceGate.Binding, context: String, args: JsonObject?): Boolean? {
        val requestId = args?.get("requestId") as? JsonPrimitive ?: return null
        if (!requestId.isString || !ID.matches(requestId.content)) return null
        return gate.cancel(view, source, mainFrame, binding, context, requestId.content)
    }

    fun applyWithCompletion(gate: BotNativeWorkspaceGate, view: Any, source: String, mainFrame: Boolean,
        binding: BotNativeWorkspaceGate.Binding, context: String, args: JsonObject?): Pair<Boolean, CompletionStage<Void>>? {
        val requestId = requestId(args) ?: return null
        return gate.cancelWithCompletion(view, source, mainFrame, binding, context, requestId)
    }
}
