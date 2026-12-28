package com.wangzan101.mika.woowbot

import java.util.Locale

/**
 * Limits for text and files another app shares into the app (owner 2026-12-25: share → pick this device's Mika
 * or a saved woowtechbot service). Pure Kotlin so the JVM tests cover it; the Android side is [BotShareInActivity].
 */
internal object BotShareInPolicy {
    /** Same cap as the website file chooser ([BotServiceActivity] onShowFileChooser takes at most 16). */
    const val MAX_FILES = 16
    const val MAX_FILE_BYTES = 100L * 1024 * 1024
    const val MAX_TOTAL_BYTES = 300L * 1024 * 1024
    const val MAX_TEXT_CHARS = 20_000
    /** Same reserve as chat attachments (Attachments.MIN_FREE): never fill the phone with copies. */
    const val MIN_FREE_BYTES = 500L * 1024 * 1024
    /** A website offer is used once and ends ten minutes after the share (owner 2026-12-25). */
    const val WEB_OFFER_MS = 10 * 60_000L
    /** Copies a website may still be uploading after its offer ended; also abandoned shares (no target picked). */
    const val WEB_KEEP_MS = 30 * 60_000L
    /** Copies waiting in Mika's composer until sent, like camera photos (AttachFiles.newCameraUri keeps a day). */
    const val MIKA_KEEP_MS = 24 * 3600_000L

    private val MIME = Regex("[a-z0-9][a-z0-9.+-]{0,63}/[a-z0-9][a-z0-9.+-]{0,126}")
    private val TOP_LEVEL = setOf("text", "image", "video", "audio", "application")
    /** Installers and programs: never staged, whatever the sending app calls them. */
    private val BLOCKED_TYPES = setOf(
        "application/vnd.android.package-archive", "application/java-archive", "application/x-java-archive",
        "application/x-msdownload", "application/x-msdos-program", "application/x-ms-installer", "application/x-msi",
        "application/x-executable", "application/x-sharedlib", "application/x-elf", "application/x-mach-binary",
        "application/x-sh", "application/x-shellscript", "text/x-sh", "text/x-shellscript",
        "application/x-bat", "application/x-apple-diskimage", "application/vnd.microsoft.portable-executable",
    )
    private val BLOCKED_EXTENSIONS = setOf(
        "apk", "apks", "apkm", "xapk", "aab", "dex", "jar", "so", "exe", "msi", "dll", "com", "scr", "bat", "cmd",
        "ps1", "vbs", "sh", "dmg", "pkg", "app",
    )
    /**
     * Owner 2026-12-27: the Play editions take no audio files (their Data safety form declares no audio files). The manifest
     * names no audio type there, but a mixed SEND_MULTIPLE arrives as a wildcard, so each file is checked here too: by its
     * type and, for a mislabelled file, by its name.
     */
    private val AUDIO_EXTENSIONS = setOf(
        "mp3", "m4a", "wav", "aac", "ogg", "oga", "opus", "flac", "amr", "awb", "mid", "midi", "wma", "aif", "aiff",
    )
    private val BY_EXTENSION = mapOf(
        "txt" to "text/plain", "md" to "text/markdown", "csv" to "text/csv", "json" to "application/json",
        "pdf" to "application/pdf", "png" to "image/png", "jpg" to "image/jpeg", "jpeg" to "image/jpeg",
        "gif" to "image/gif", "webp" to "image/webp", "heic" to "image/heic", "mp4" to "video/mp4",
        "mov" to "video/quicktime", "mp3" to "audio/mpeg", "m4a" to "audio/mp4", "wav" to "audio/wav",
        "zip" to "application/zip", "doc" to "application/msword", "xls" to "application/vnd.ms-excel",
        "ppt" to "application/vnd.ms-powerpoint",
        "docx" to "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xlsx" to "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "pptx" to "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    )

    /** `type/subtype` in lower case without parameters; null for anything else, wildcards included. */
    fun concreteMime(raw: String?): String? {
        val type = raw?.substringBefore(';')?.trim()?.lowercase(Locale.ROOT) ?: return null
        return type.takeIf { MIME.matches(it) }
    }

    /**
     * The type a staged file is offered as: the provider's own type first, then the intent's (when it names one type), then
     * the file name. Null means the file is refused: an unknown top-level type, an installer or program, or a blocked name.
     * With [audio] false (the Play editions) audio is refused too, by type or by an audio file name.
     */
    fun fileMime(providerType: String?, intentType: String?, name: String, audio: Boolean = true): String? {
        if (extension(name) in BLOCKED_EXTENSIONS) return null
        if (!audio && extension(name) in AUDIO_EXTENSIONS) return null
        val type = concreteMime(providerType) ?: concreteMime(intentType) ?: BY_EXTENSION[extension(name)] ?: "application/octet-stream"
        if (type.substringBefore('/') !in TOP_LEVEL || type in BLOCKED_TYPES) return null
        if (!audio && type.substringBefore('/') == "audio") return null
        return type
    }

    /**
     * Only `content://` from another app. `file://` is refused (another app's private path or ours), and so is any authority
     * of this package: a crafted share must not make us copy our own private files out to a website.
     */
    fun sourceAllowed(scheme: String?, authority: String?, packageName: String): Boolean {
        if (scheme?.lowercase(Locale.ROOT) != "content" || authority.isNullOrBlank()) return false
        val host = authority.substringAfterLast('@').lowercase(Locale.ROOT)
        val own = packageName.lowercase(Locale.ROOT)
        return host != own && !host.startsWith("$own.")
    }

    class Text(val value: String, val truncated: Boolean)

    /**
     * Subject and text as one draft: the subject first when the text does not already contain it. Control characters other
     * than new lines and tabs, and direction overrides (spoofing), are removed. Longer than [MAX_TEXT_CHARS] is cut there,
     * never inside a surrogate pair.
     */
    fun text(subject: CharSequence?, body: CharSequence?): Text {
        val s = clean(subject?.toString().orEmpty()).trim()
        val b = clean(body?.toString().orEmpty()).trim()
        val joined = when {
            s.isEmpty() -> b
            b.isEmpty() -> s
            b.contains(s) -> b
            else -> "$s\n$b"
        }
        if (joined.length <= MAX_TEXT_CHARS) return Text(joined, false)
        var end = MAX_TEXT_CHARS
        if (Character.isHighSurrogate(joined[end - 1])) end--
        return Text(joined.substring(0, end), true)
    }

    private fun clean(s: String): String = buildString(minOf(s.length, MAX_TEXT_CHARS + 64)) {
        for (c in s) {
            if (length > MAX_TEXT_CHARS + 64) break
            if (c == '\r') continue
            if (c.isISOControl() && c != '\n' && c != '\t') continue
            if (c in '‪'..'‮' || c in '⁦'..'⁩' || c == '‎' || c == '‏' || c == '؜') continue
            append(c)
        }
    }

    /**
     * Whether a staged file fits the website's `accept`: MIME types (`image/png`), wildcards (`image/` + `*`) and extensions
     * (`.pdf`), possibly comma separated in one entry. No usable entry accepts everything, like the system picker.
     */
    fun matchesAccept(name: String, mime: String, acceptTypes: Array<String>?): Boolean {
        val tokens = acceptTypes.orEmpty().flatMap { it.split(',') }.map { it.trim().lowercase(Locale.ROOT) }.filter { it.isNotEmpty() }
        if (tokens.isEmpty()) return true
        val type = mime.lowercase(Locale.ROOT)
        return tokens.any { token ->
            when {
                token == "*/*" || token == "*" -> true
                token.startsWith(".") -> name.lowercase(Locale.ROOT).endsWith(token) && token.length > 1
                token.endsWith("/*") -> type.startsWith(token.dropLast(1))
                else -> type == token
            }
        }
    }

    /** What the website's chooser may be offered: matching files, one when the page asked for a single file. */
    fun <T> forChooser(files: List<T>, name: (T) -> String, mime: (T) -> String, acceptTypes: Array<String>?, multiple: Boolean): List<T> {
        val matching = files.filter { matchesAccept(name(it), mime(it), acceptTypes) }.take(MAX_FILES)
        return if (multiple) matching else matching.take(1)
    }

    private fun extension(name: String): String = name.substringAfterLast('.', "").lowercase(Locale.ROOT)
}
