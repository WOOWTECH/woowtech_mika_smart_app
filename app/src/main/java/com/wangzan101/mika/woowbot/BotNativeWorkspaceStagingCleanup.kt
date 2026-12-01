package com.wangzan101.mika.woowbot

import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.attribute.BasicFileAttributes

/** The caller must exclusively control the private staging directory for the dispatcher's lifetime. */
internal class BotNativeWorkspaceStagingCleanup(
    private val onFailure: () -> Unit = {},
    private val retryInExclusiveDirectory: Boolean = false,
    private val delete: (File) -> Boolean = { it.delete() },
) {
    internal class FileToken(val file: File, val fileKey: Any?)
    private val lock = Any()
    private var failed = false
    private var retried = false
    private val pending = ArrayList<FileToken>()

    /** Failure to obtain a stable identity disables retry for this file. */
    fun track(file: File): FileToken = FileToken(file, if (retryInExclusiveDirectory) identity(file) else null)

    fun erase(token: FileToken) {
        val removed = try { delete(token.file) } catch (_: Exception) { false }
        if (!removed) {
            val notify = synchronized(lock) {
                val first = !failed
                failed = true
                if (!retried && token.fileKey != null && pending.size < MAX_RETRIES) pending.add(token)
                first
            }
            if (notify) onFailure()
        }
    }

    /** One bounded pass after owned operations and both brokers have closed. Failure stays sticky. */
    fun retryAfterClose() {
        val retry = synchronized(lock) {
            if (retried) return
            retried = true
            pending.toList().also { pending.clear() }
        }
        retry.forEach { token ->
            if (identity(token.file) == token.fileKey) try { delete(token.file) } catch (_: Exception) { }
        }
    }

    fun hasFailed(): Boolean = synchronized(lock) { failed }
    fun check() { if (hasFailed()) throw StagingCleanupFailure() }

    private fun identity(file: File): Any? = try {
        val attrs = Files.readAttributes(file.toPath(), BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
        if (attrs.isRegularFile) attrs.fileKey() else null
    } catch (_: Exception) { null }

    companion object { private const val MAX_RETRIES = 8 }
}

internal class StagingCleanupFailure : IllegalStateException("Staged transfer file removal failed")
