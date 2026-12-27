package com.wangzan101.mika.woowbot

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import java.io.File
import java.io.InputStream
import java.util.UUID

/**
 * App-private copies of shared files, in `cache/sharein/<created>-<uuid>/<index>/<name>` (BotShareInProvider serves them
 * read-only to this app's own WebView and chat import). Another app's `content://` grant is read once, right away, and
 * never kept. A session is marked with the target the user picked, which decides how long it stays ([sweep]).
 */
internal class BotShareInStore(private val root: File, private val now: () -> Long = System::currentTimeMillis) {
    class Session(val id: String, val dir: File)
    class Staged(val file: File, val size: Long)
    enum class Target { Mika, Web }

    fun newSession(): Session {
        val id = "${now()}-${UUID.randomUUID()}"
        val dir = File(root, id)
        check(dir.mkdirs()) { "cannot create share session" }
        return Session(id, dir)
    }

    fun session(id: String): Session? = id.takeIf { SESSION.matches(it) }?.let { File(root, it) }?.takeIf { it.isDirectory }?.let { Session(id, it) }

    /**
     * Copies at most [maxBytes] from [input] into the session; null (and nothing left behind) when it is longer. [name] must
     * already be a safe single path segment (Attachments.safeName).
     */
    fun stage(session: Session, index: Int, name: String, input: InputStream, maxBytes: Long): Staged? {
        require(index in 0 until BotShareInPolicy.MAX_FILES)
        require(name.isNotEmpty() && name != "." && name != ".." && '/' !in name && '\\' !in name && name.none { it.isISOControl() })
        val dir = File(session.dir, index.toString())
        check(dir.mkdirs() || dir.isDirectory)
        val file = File(dir, name)
        require(file.canonicalFile.parentFile == dir.canonicalFile)
        var size = 0L
        try {
            file.outputStream().use { out ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    size += read
                    if (size > maxBytes) { out.close(); file.delete(); dir.delete(); return null }
                    out.write(buffer, 0, read)
                }
            }
        } catch (error: Exception) {
            file.delete(); dir.delete(); throw error
        }
        return Staged(file, size)
    }

    fun mark(id: String, target: Target) {
        val session = session(id) ?: return
        File(session.dir, MARK_PREFIX + target.name.lowercase()).writeText("")
    }

    fun discard(id: String) { session(id)?.dir?.deleteRecursively() }

    /** Removes sessions past their time: Mika copies after a day, website copies and unclaimed shares after 30 minutes. */
    fun sweep() {
        val time = now()
        root.listFiles().orEmpty().forEach { dir ->
            val created = dir.name.takeIf { SESSION.matches(it) }?.substringBefore('-')?.toLongOrNull()
            if (created == null) { dir.deleteRecursively(); return@forEach }
            val keep = if (File(dir, MARK_PREFIX + "mika").exists()) BotShareInPolicy.MIKA_KEEP_MS else BotShareInPolicy.WEB_KEEP_MS
            if (time - created > keep || created > time + 60_000L) dir.deleteRecursively()
        }
    }

    fun freeBytes(): Long = (root.takeIf { it.exists() } ?: root.parentFile ?: root).usableSpace

    private companion object {
        val SESSION = Regex("[0-9]{1,15}-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
        const val MARK_PREFIX = ".target-"
    }
}

/** One staged file as the rest of the app sees it: a `content://` string of this app's own share-in provider. */
internal data class BotShareInFile(val uri: String, val name: String, val mime: String, val size: Long)

/** Text and files the user sent to this device's Mika; the chat puts them in the composer and nothing is sent by itself. */
internal class BotShareInMikaHandoff(val id: String, val text: String, val files: List<BotShareInFile>)

/**
 * Files waiting for the next file chooser of one saved service. Bound to the service's current WebKit profile, so a logout
 * or removal (a new profile) ends it; used once; ends at [expiresAt].
 */
internal class BotShareInWebOffer(
    val serviceId: String, val profileName: String, val sessionId: String,
    val files: List<BotShareInFile>, val expiresAt: Long,
)

/** Process-local hand-offs from [BotShareInActivity]. Nothing here can be set from another app's intent. */
internal object BotShareInbox {
    private val mika = MutableStateFlow<BotShareInMikaHandoff?>(null)
    val forMika: StateFlow<BotShareInMikaHandoff?> = mika
    private var web: BotShareInWebOffer? = null

    @Synchronized fun offerMika(handoff: BotShareInMikaHandoff) { mika.value = handoff }

    /** The chat took it; a newer share keeps waiting. */
    @Synchronized fun takeMika(id: String): BotShareInMikaHandoff? = mika.value?.takeIf { it.id == id }?.also { mika.value = null }

    /** A new website share replaces an older one (its files are swept with their session). */
    @Synchronized fun offerWeb(offer: BotShareInWebOffer) { web = offer }

    @Synchronized fun peekWeb(serviceId: String, profileName: String, now: Long): BotShareInWebOffer? {
        val offer = web ?: return null
        if (now >= offer.expiresAt) { web = null; return null }
        return offer.takeIf { it.serviceId == serviceId && it.profileName == profileName }
    }

    /** Ends [offer] whether it was used or declined; false when it already ended or was replaced. */
    @Synchronized fun endWeb(offer: BotShareInWebOffer): Boolean = (web === offer).also { if (it) web = null }

    @Synchronized internal fun resetForTest() { mika.value = null; web = null }
}
