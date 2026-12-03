package com.wangzan101.mika.woowbot

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Handler
import android.os.HandlerThread
import android.os.ParcelFileDescriptor
import android.os.ProxyFileDescriptorCallback
import android.os.SystemClock
import android.os.storage.StorageManager
import android.provider.OpenableColumns
import android.system.ErrnoException
import android.system.OsConstants
import java.io.FileNotFoundException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** Only explicit read grants reach this private provider. No filesystem paths/metadata on the wire. */
class BotWebShareProvider : ContentProvider() {
    override fun onCreate(): Boolean {
        BotWebShareFiles.initialize(requireNotNull(context))
        return true
    }
    private fun location(uri: Uri): Pair<String, Int> {
        if (uri.scheme != "content" || uri.authority != requireNotNull(context).packageName + ".webshare" ||
            uri.query != null || uri.fragment != null || uri.pathSegments.size != 2) throw FileNotFoundException()
        val id = uri.pathSegments[0]
        val index = uri.pathSegments[1].toIntOrNull() ?: throw FileNotFoundException()
        if (!Regex("[a-f0-9-]{36}").matches(id) || index !in 0 until BotWebSharePolicy.MAX_FILES ||
            uri.toString() != BotWebShareFiles.uri(requireNotNull(context), id, index).toString()) throw FileNotFoundException()
        return id to index
    }
    override fun getType(uri: Uri): String = location(uri).let { (id, i) -> BotWebShareFiles.store(requireNotNull(context)).metadata(id, i).type }
    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor {
        val (id, i) = location(uri)
        val meta = BotWebShareFiles.store(requireNotNull(context)).metadata(id, i)
        val columns = (projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE))
            .filter { it == OpenableColumns.DISPLAY_NAME || it == OpenableColumns.SIZE }.toTypedArray()
        return MatrixCursor(columns).apply { addRow(columns.map { if (it == OpenableColumns.DISPLAY_NAME) meta.name else meta.size }) }
    }
    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw FileNotFoundException("Read only")
        val ctx = requireNotNull(context)
        val (id, index) = location(uri)
        val store = BotWebShareFiles.store(ctx)
        val permit = synchronized(store) {
            store.metadata(id, index) // metadata + permit acquisition atomic against lease retirement
            BotWebShareFiles.readers.acquire(id) ?: throw FileNotFoundException("Too many readers")
        }
        try {
            return ctx.getSystemService(StorageManager::class.java).openProxyFileDescriptor(
                ParcelFileDescriptor.MODE_READ_ONLY, object : ProxyFileDescriptorCallback() {
                    override fun onGetSize(): Long = io {
                        check(BotWebShareFiles.readers.valid(permit)); store.metadata(id, index).size.toLong()
                    }
                    override fun onRead(offset: Long, size: Int, data: ByteArray): Int = io {
                        check(BotWebShareFiles.readers.valid(permit)); store.read(id, index, offset, size, data)
                    }
                    override fun onWrite(offset: Long, size: Int, data: ByteArray): Int = throw ErrnoException("read only", OsConstants.EBADF)
                    override fun onFsync() {}
                    override fun onRelease() { BotWebShareFiles.readers.release(permit) }
                }, BotWebShareFiles.readerHandler)
        } catch (e: Exception) {
            BotWebShareFiles.readers.release(permit)
            throw FileNotFoundException("Share unavailable").apply { initCause(e) }
        }
    }
    private fun <T> io(block: () -> T): T = try { block() } catch (_: Exception) { throw ErrnoException("share expired/unavailable", OsConstants.EIO) }
    override fun insert(uri: Uri, values: ContentValues?): Uri? = throw SecurityException("Read only")
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = throw SecurityException("Read only")
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = throw SecurityException("Read only")
}

/** App-process ownership, independent from activities. Never use a second store for this root. */
internal object BotWebShareFiles {
    val worker = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "web-share-files").apply { isDaemon = true } }
    val readers = BotWebShareReaders()
    val readerHandler by lazy { Handler(HandlerThread("web-share-read").apply { start() }.looper) }
    private var instance: BotWebShareStore? = null
    private var scheduled = false
    @Synchronized fun store(context: Context): BotWebShareStore {
        instance?.let { return it }
        val app = context.applicationContext
        val created = BotWebShareStore(app.cacheDir.toPath().resolve("web-share-leases"), SystemClock::elapsedRealtime, retired = { id ->
            readers.retire(id)
            repeat(BotWebSharePolicy.MAX_FILES) { i ->
                runCatching { app.revokeUriPermission(uri(app, id, i), Intent.FLAG_GRANT_READ_URI_PERMISSION) }
            }
        })
        instance = created
        return created
    }
    @Synchronized fun initialize(context: Context) {
        if (scheduled) return
        scheduled = true
        val app = context.applicationContext
        // On every process start remove old files; no persisted capability survives a restart.
        worker.scheduleWithFixedDelay({ runCatching { store(app).sweep() } }, 0, 1, TimeUnit.SECONDS)
    }
    fun uri(context: Context, id: String, index: Int): Uri = Uri.Builder().scheme("content")
        .authority(context.packageName + ".webshare").appendPath(id).appendPath(index.toString()).build()
}
