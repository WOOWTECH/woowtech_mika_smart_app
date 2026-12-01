package android.util
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
/** JVM stand-in for the relevant Android AtomicFile read/legacy-recovery behavior. */
class AtomicFile(val baseFile: File) {
    private val pending = File(baseFile.path + ".new")
    fun openRead(): FileInputStream {
        openReadCalls++
        val backup = File(baseFile.path + ".bak")
        if (backup.exists() && !failRestore) Files.move(backup.toPath(), baseFile.toPath(), StandardCopyOption.REPLACE_EXISTING)
        if (baseFile.exists() && pending.exists()) pending.delete()
        return FileInputStream(baseFile)
    }
    fun startWrite(): FileOutputStream = FileOutputStream(pending)
    fun finishWrite(stream: FileOutputStream) {
        // Android logs rather than throws on sync, close or rename failure.
        runCatching { stream.fd.sync() }
        runCatching { stream.close() }
        if (silentNextFinish) { silentNextFinish = false; return }
        runCatching { Files.move(pending.toPath(), baseFile.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE) }
    }
    fun failWrite(stream: FileOutputStream) { runCatching { stream.close() }; pending.delete() }
    companion object { var silentNextFinish = false; var failRestore = false; var openReadCalls = 0 }
}
