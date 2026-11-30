package com.wangzan101.mika.woowbot

import android.app.Activity
import android.view.View

/** Flavor-owned camera implementation; decoded data is delivered only in memory. */
interface BotInlineScanner : AutoCloseable {
    val view: View
    fun setTorch(enabled: Boolean)

    companion object {
        fun create(activity: Activity, onCode: (String) -> Unit, onError: () -> Unit): BotInlineScanner =
            Class.forName("com.wangzan101.mika.woowbot.DirectBotInlineScanner")
                .getConstructor(Activity::class.java, Function1::class.java, Function0::class.java)
                .newInstance(activity, onCode, onError) as BotInlineScanner
    }
}
