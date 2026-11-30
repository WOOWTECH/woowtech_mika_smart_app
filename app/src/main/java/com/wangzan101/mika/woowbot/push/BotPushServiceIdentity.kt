package com.wangzan101.mika.woowbot.push

import android.content.Context
import com.wangzan101.mika.woowbot.BotNativeStore
import com.wangzan101.mika.woowbot.BotServices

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
}
