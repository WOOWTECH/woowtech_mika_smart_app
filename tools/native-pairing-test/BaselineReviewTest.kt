package com.wangzan101.mika.woowbot

import android.content.Context
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

/** Negative control: run only against the extracted, unmodified 54284630 store. */
class BaselineReviewTest {
    @Test fun oldStoreTreatsLoneNewAsEmptyAndNextSaveDeletesIt() {
        val dir = Files.createTempDirectory("review-baseline-new-").toFile()
        try {
            val pending = dir.resolve("woowbot-native-connections.enc.new")
            pending.writeText("synthetic uncommitted credential")
            val store = BotNativeStore(Context(dir))
            assertTrue(store.all().isEmpty())
            assertTrue(pending.exists())
            store.add("https://fixture.example", BotPairingSession("fixture", "{}"))
            assertFalse("AtomicFile openRead deleted the only legacy pending file", pending.exists())
        } finally { dir.deleteRecursively() }
    }
}
