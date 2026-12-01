package android.system

import java.io.FileDescriptor
import java.nio.channels.FileChannel
import java.nio.file.Path
import java.nio.file.StandardOpenOption
import java.util.concurrent.ConcurrentHashMap

class ErrnoException(message: String, cause: Throwable? = null) : Exception(message, cause)
object OsConstants { const val O_RDONLY = 0; fun S_ISDIR(mode: Int) = mode == 1 }
class StructStat(val st_mode: Int)
object Os {
    private val directories = ConcurrentHashMap<FileDescriptor, FileChannel>()
    fun open(path: String, flags: Int, mode: Int): FileDescriptor = try {
        val descriptor = FileDescriptor()
        directories[descriptor] = FileChannel.open(Path.of(path), StandardOpenOption.READ)
        descriptor
    } catch (e: Exception) { throw ErrnoException("open", e) }
    fun fstat(descriptor: FileDescriptor): StructStat {
        if (!directories.containsKey(descriptor)) throw ErrnoException("unknown descriptor")
        return StructStat(1)
    }
    fun fsync(fd: FileDescriptor) { try { requireNotNull(directories[fd]).force(true) } catch (e: Exception) { throw ErrnoException("fsync", e) } }
    fun close(fd: FileDescriptor) { try { requireNotNull(directories.remove(fd)).close() } catch (e: Exception) { throw ErrnoException("close", e) } }
}
