package com.wangzan101.mika.woowbot

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Share from another app (owner 2026-12-25): what is accepted before anything is copied or offered. Not run yet. */
class BotShareInPolicyTest {
    private val pkg = "io.woowtech.agent"

    @Test fun onlyContentFromAnotherAppIsRead() {
        assertTrue(BotShareInPolicy.sourceAllowed("content", "com.example.gallery.provider", pkg))
        assertTrue(BotShareInPolicy.sourceAllowed("CONTENT", "media", pkg))
        assertFalse(BotShareInPolicy.sourceAllowed("file", "", pkg))
        assertFalse(BotShareInPolicy.sourceAllowed("file", null, pkg))
        assertFalse(BotShareInPolicy.sourceAllowed("http", "example.com", pkg))
        assertFalse(BotShareInPolicy.sourceAllowed(null, "media", pkg))
        assertFalse(BotShareInPolicy.sourceAllowed("content", "", pkg))
        // Our own providers: a crafted share must not copy this app's private files out.
        for (own in listOf("io.woowtech.agent", "io.woowtech.agent.attachfiles", "io.woowtech.agent.webfiles",
            "io.woowtech.agent.sharein", "IO.WOOWTECH.AGENT.webshare", "0@io.woowtech.agent.attachfiles")) {
            assertFalse(own, BotShareInPolicy.sourceAllowed("content", own, pkg))
        }
        assertTrue(BotShareInPolicy.sourceAllowed("content", "io.woowtech.agentx.files", pkg))
    }

    @Test fun installersAndProgramsAreRefused() {
        assertNull(BotShareInPolicy.fileMime("application/vnd.android.package-archive", null, "a.zip"))
        assertNull(BotShareInPolicy.fileMime("application/octet-stream", null, "update.apk"))
        assertNull(BotShareInPolicy.fileMime("image/png", null, "photo.APK"))
        assertNull(BotShareInPolicy.fileMime(null, null, "run.sh"))
        assertNull(BotShareInPolicy.fileMime("application/x-msdownload", null, "setup.bin"))
        assertNull(BotShareInPolicy.fileMime("font/woff2", null, "font.woff2"))
        assertNull(BotShareInPolicy.fileMime("x-custom/thing", null, "thing.dat"))
    }

    /** Owner 2026-12-27: the Play editions take no audio files; the direct edition still does (the default). */
    @Test fun playEditionsRefuseAudio() {
        assertEquals("audio/mpeg", BotShareInPolicy.fileMime("audio/mpeg", "audio/*", "song.mp3"))
        assertNull(BotShareInPolicy.fileMime("audio/mpeg", "audio/*", "song.mp3", audio = false))
        assertNull(BotShareInPolicy.fileMime(null, "*/*", "voice.m4a", audio = false))
        assertNull(BotShareInPolicy.fileMime("audio/ogg", "*/*", "clip", audio = false))
        // A mislabelled audio file in a mixed share is still refused by its name.
        assertNull(BotShareInPolicy.fileMime("application/octet-stream", "*/*", "memo.WAV", audio = false))
        assertEquals("image/png", BotShareInPolicy.fileMime("image/png", "*/*", "a.png", audio = false))
        assertEquals("application/pdf", BotShareInPolicy.fileMime(null, "*/*", "report.pdf", audio = false))
        assertEquals("video/mp4", BotShareInPolicy.fileMime("video/mp4", "video/*", "clip.mp4", audio = false))
    }

    @Test fun typeComesFromProviderThenIntentThenName() {
        assertEquals("image/png", BotShareInPolicy.fileMime("image/png; charset=binary", "image/*", "x.jpg"))
        assertEquals("application/pdf", BotShareInPolicy.fileMime(null, "application/pdf", "report"))
        assertEquals("image/jpeg", BotShareInPolicy.fileMime(null, "image/*", "IMG_1.JPG"))
        assertEquals("application/octet-stream", BotShareInPolicy.fileMime(null, "*/*", "data.bin"))
        assertEquals("text/plain", BotShareInPolicy.fileMime("TEXT/PLAIN", null, "note"))
        assertNull(BotShareInPolicy.concreteMime("image/*"))
        assertNull(BotShareInPolicy.concreteMime("*/*"))
        assertNull(BotShareInPolicy.concreteMime("../etc"))
    }

    @Test fun textIsCleanedJoinedAndCapped() {
        assertEquals("Title\nBody", BotShareInPolicy.text("Title", "Body").value)
        assertEquals("see Title here", BotShareInPolicy.text("Title", "see Title here").value)
        assertEquals("only", BotShareInPolicy.text(null, "  only  ").value)
        assertEquals("a\nb\tc", BotShareInPolicy.text(null, "a\r\nb\tc\u0000").value)
        assertEquals("spoof", BotShareInPolicy.text(null, "‮spoof⁦").value)
        val long = BotShareInPolicy.text(null, "字".repeat(BotShareInPolicy.MAX_TEXT_CHARS + 5))
        assertTrue(long.truncated)
        assertEquals(BotShareInPolicy.MAX_TEXT_CHARS, long.value.length)
        val emoji = BotShareInPolicy.text(null, "a" + "😀".repeat(BotShareInPolicy.MAX_TEXT_CHARS))
        assertTrue(emoji.truncated)
        assertFalse(Character.isHighSurrogate(emoji.value.last()))
        assertFalse(BotShareInPolicy.text("", "").truncated)
        assertEquals("", BotShareInPolicy.text(null, null).value)
    }

    @Test fun acceptMatchesTypesWildcardsAndExtensions() {
        assertTrue(BotShareInPolicy.matchesAccept("a.pdf", "application/pdf", null))
        assertTrue(BotShareInPolicy.matchesAccept("a.pdf", "application/pdf", arrayOf("")))
        assertTrue(BotShareInPolicy.matchesAccept("a.png", "image/png", arrayOf("image/*")))
        assertFalse(BotShareInPolicy.matchesAccept("a.pdf", "application/pdf", arrayOf("image/*")))
        assertTrue(BotShareInPolicy.matchesAccept("A.PDF", "application/octet-stream", arrayOf(".pdf")))
        assertTrue(BotShareInPolicy.matchesAccept("a.csv", "text/csv", arrayOf("image/png,.csv")))
        assertFalse(BotShareInPolicy.matchesAccept("a.csv", "text/csv", arrayOf(".")))
        assertTrue(BotShareInPolicy.matchesAccept("x", "video/mp4", arrayOf("*/*")))
    }

    @Test fun chooserGetsMatchingFilesAndOneForASingleFilePage() {
        val files = listOf("a.png" to "image/png", "b.pdf" to "application/pdf", "c.jpg" to "image/jpeg")
        val images = BotShareInPolicy.forChooser(files, { it.first }, { it.second }, arrayOf("image/*"), multiple = true)
        assertEquals(listOf("a.png", "c.jpg"), images.map { it.first })
        assertEquals(listOf("a.png"), BotShareInPolicy.forChooser(files, { it.first }, { it.second }, null, multiple = false).map { it.first })
        assertTrue(BotShareInPolicy.forChooser(files, { it.first }, { it.second }, arrayOf("audio/*"), multiple = true).isEmpty())
        val many = (1..40).map { "f$it.txt" to "text/plain" }
        assertEquals(BotShareInPolicy.MAX_FILES, BotShareInPolicy.forChooser(many, { it.first }, { it.second }, null, multiple = true).size)
    }
}
