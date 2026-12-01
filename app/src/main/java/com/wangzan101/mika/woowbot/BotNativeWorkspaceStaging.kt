package com.wangzan101.mika.woowbot

import java.io.Closeable
import java.nio.channels.FileChannel
import java.nio.channels.FileLock
import java.nio.channels.OverlappingFileLockException
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.nio.file.SimpleFileVisitor
import java.nio.file.StandardOpenOption
import java.nio.file.attribute.BasicFileAttributes
import java.util.UUID

/** One private generation directory, held by an OS file lock until all its transfers have stopped. */
internal class BotNativeWorkspaceStaging private constructor(val directory: Path, private val channel: FileChannel,
    private val lock: FileLock) : Closeable {
    private var closed = false

    @Synchronized override fun close() {
        if (closed) return
        closed = true
        try { deleteTree(directory) } finally { try { lock.release() } finally { channel.close() } }
    }

    companion object {
        private val NAME = Regex("workspace-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
        private const val LOCK_FILE = ".owner-lock"

        /** The root must be an application-private directory dedicated to these staging generations. */
        fun create(root: Path): BotNativeWorkspaceStaging {
            require(Files.isDirectory(root, LinkOption.NOFOLLOW_LINKS))
            val directory = Files.createDirectory(root.resolve("workspace-${UUID.randomUUID()}"))
            var channel: FileChannel? = null
            try {
                channel = FileChannel.open(directory.resolve(LOCK_FILE), StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE)
                val lock = channel.lock()
                // A concurrent cleaner can have removed the newly created directory before this lock was acquired.
                if (!Files.isRegularFile(directory.resolve(LOCK_FILE), LinkOption.NOFOLLOW_LINKS))
                    throw java.io.IOException("STAGING_UNAVAILABLE")
                return BotNativeWorkspaceStaging(directory, channel, lock)
            } catch (error: Exception) {
                runCatching { channel?.close() }
                runCatching { deleteTree(directory) }
                throw error
            }
        }

        /** Remove only unlocked generation directories; live generations and symlinks are never followed. */
        fun cleanAbandoned(root: Path): Int {
            require(Files.isDirectory(root, LinkOption.NOFOLLOW_LINKS))
            var removed = 0
            Files.newDirectoryStream(root).use { entries ->
                for (directory in entries) {
                    if (!NAME.matches(directory.fileName.toString()) || !Files.isDirectory(directory, LinkOption.NOFOLLOW_LINKS)) continue
                    val lockPath = directory.resolve(LOCK_FILE)
                    if (!Files.isRegularFile(lockPath, LinkOption.NOFOLLOW_LINKS)) continue
                    val channel = try { FileChannel.open(lockPath, StandardOpenOption.WRITE, LinkOption.NOFOLLOW_LINKS) }
                        catch (_: NoSuchFileException) { continue }
                    channel.use {
                        val lock = try { it.tryLock() } catch (_: OverlappingFileLockException) { null }
                        if (lock != null) lock.use { deleteTree(directory); removed++ }
                    }
                }
            }
            return removed
        }

        private fun deleteTree(root: Path) {
            Files.walkFileTree(root, object : SimpleFileVisitor<Path>() {
                override fun visitFile(file: Path, attrs: BasicFileAttributes): java.nio.file.FileVisitResult {
                    if (file != root.resolve(LOCK_FILE)) Files.delete(file)
                    return java.nio.file.FileVisitResult.CONTINUE
                }
                override fun postVisitDirectory(dir: Path, exc: java.io.IOException?): java.nio.file.FileVisitResult {
                    if (exc != null) throw exc
                    if (dir == root) Files.deleteIfExists(root.resolve(LOCK_FILE))
                    Files.delete(dir); return java.nio.file.FileVisitResult.CONTINUE
                }
            })
        }
    }
}
