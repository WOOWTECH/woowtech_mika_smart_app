package com.wangzan101.mika.woowbot

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentSender
import android.os.Parcelable

/**
 * Every system chooser this app opens (share sheet, "open with") goes through here, so this app's own share entry
 * ([BotShareInActivity], woowtech flavor manifest) is never listed: a share started inside the app cannot loop back into it.
 * EXTRA_EXCLUDE_COMPONENTS needs API 24; minSdk is 30. In an edition without that entry the excluded name matches
 * nothing. BotShareInActivity also refuses a share whose referrer is this app (second line of defence).
 * Source guard on the direct line: tools/woowtechbot-ui/test-android-share-manifest.py (not on the Play branch). Not compiled
 * or run yet.
 */
internal object BotShareOut {
    fun chooser(context: Context, target: Intent, title: CharSequence?, sender: IntentSender? = null): Intent {
        val chooser = if (sender == null) Intent.createChooser(target, title) else Intent.createChooser(target, title, sender)
        return chooser.putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS, arrayOf<Parcelable>(shareInComponent(context)))
    }

    fun shareInComponent(context: Context) = ComponentName(context.packageName, BotShareInActivity::class.java.name)
}
