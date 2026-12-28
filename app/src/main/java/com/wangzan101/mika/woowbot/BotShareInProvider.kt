package com.wangzan101.mika.woowbot

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.ParcelFileDescriptor
import androidx.core.content.FileProvider
import java.io.File

/**
 * Read-only `content://` addresses for copies of shared files (woowtech res/xml/share_in_files.xml: cache/sharein/ only).
 * Declared in the woowtech manifest, not exported; its only readers are this app's own WebView file chooser and the chat
 * import. FileProvider requires grantUriPermissions, but no address is ever granted to another app.
 */
class BotShareInProvider : FileProvider() {
    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor? {
        if (mode != "r") throw SecurityException("read-only")
        return super.openFile(uri, mode)
    }

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0

    companion object {
        fun authority(packageName: String) = "$packageName.sharein"
        fun root(context: Context) = File(context.cacheDir, "sharein")
        fun uriFor(context: Context, file: File): Uri = getUriForFile(context, authority(context.packageName), file)
    }
}
