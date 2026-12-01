package android.util
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
/** JVM stand-in with controlled failure; not an Android AtomicFile implementation. */
class AtomicFile(val baseFile: File) {
    private val pending = File(baseFile.path + ".fixture-pending")
    fun openRead() = FileInputStream(baseFile)
    fun startWrite(): FileOutputStream = FileOutputStream(pending)
    fun finishWrite(stream: FileOutputStream) {
        stream.close()
        if (failNextFinish) { failNextFinish = false; throw IOException("fixture finish failure") }
        Files.move(pending.toPath(), baseFile.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
    }
    fun failWrite(stream: FileOutputStream) { stream.close(); pending.delete() }
    companion object { var failNextFinish = false }
}
