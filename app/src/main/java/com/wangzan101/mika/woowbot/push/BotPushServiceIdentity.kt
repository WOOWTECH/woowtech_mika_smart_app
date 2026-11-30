package com.wangzan101.mika.woowbot.push

import android.content.Context
import com.wangzan101.mika.woowbot.BotNativeStore
import com.wangzan101.mika.woowbot.BotServices
import com.wangzan101.mika.core.woowbot.push.BotNativePushNavigation
import com.wangzan101.mika.core.woowbot.push.BotNativePushCredentials
import com.wangzan101.mika.core.woowbot.push.BotNativeTapStatus
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/** Return a stable, credential-free local identity only if exactly one active service owns the ID. */
internal object BotPushServiceIdentity {
    fun profile(context: Context, serviceId: String): String? {
        val web = runCatching { BotServices.registry(context).find(serviceId)?.takeIf { it.enabled } }.getOrElse { return null }
        // Storage failures must not be mistaken for a missing native service.
        val natives = runCatching { BotNativeStore(context).all() }.getOrNull() ?: return null
        val native = natives.singleOrNull { it.id == serviceId }
        if ((web != null) == (native != null)) return null
        return if (native != null) "native:${native.id}" else web!!.profileId
    }
    fun nativeTapStatus(context: Context, serviceId: String, identity: String?): BotNativeTapStatus {
        if (identity == null || !identity.matches(Regex("[0-9a-f]{64}"))) return BotNativeTapStatus.REJECT
        val web = runCatching { BotServices.registry(context).find(serviceId)?.takeIf { it.enabled } }
            .getOrElse { return BotNativeTapStatus.RETRY }
        val entries = runCatching { BotNativeStore(context).all() }.getOrElse { return BotNativeTapStatus.RETRY }
        val entry = entries.singleOrNull { it.id == serviceId }
        if (web != null || entry == null) return BotNativeTapStatus.REJECT
        val session = runCatching { Json.parseToJsonElement(entry.session).jsonObject["id"]?.jsonPrimitive?.contentOrNull }
            .getOrNull() ?: return BotNativeTapStatus.RETRY
        val environment = entry.environmentId ?: return BotNativeTapStatus.RETRY
        val captured = runCatching { BotNativePushCredentials(entry.id, entry.origin, entry.token, session, environment) }
            .getOrElse { return BotNativeTapStatus.RETRY }
        val binding = runCatching { BotPushPreferencesLedger(context).read().singleOrNull { it.serviceId == serviceId } }
            .getOrElse { return BotNativeTapStatus.RETRY }
        if (!BotNativePushNavigation.identityMatches(identity, captured.binding.authIdentity, binding?.authIdentity))
            return BotNativeTapStatus.REJECT
        val controller = BotPushRuntime.controller ?: return BotNativeTapStatus.RETRY
        if (!controller.optedIn) return BotNativeTapStatus.REJECT
        return if (controller.acceptsIdentity(serviceId, identity)) BotNativeTapStatus.VERIFIED else BotNativeTapStatus.RETRY
    }
    fun nativeTapCurrent(context: Context, serviceId: String, identity: String?) =
        nativeTapStatus(context, serviceId, identity) == BotNativeTapStatus.VERIFIED
}
