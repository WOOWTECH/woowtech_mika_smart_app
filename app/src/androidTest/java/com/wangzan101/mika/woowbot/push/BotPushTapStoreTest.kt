package com.wangzan101.mika.woowbot.push

import android.content.ContextWrapper
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.core.woowbot.push.BotPushTarget
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.UUID

@RunWith(AndroidJUnit4::class)
class BotPushTapStoreTest {
    @Test fun pendingTapSurvivesRecreationAndOldIdentityCannotEraseReplacement() {
        val base = InstrumentationRegistry.getInstrumentation().targetContext
        val directory = File(base.cacheDir, "tap-store-${UUID.randomUUID()}").apply { check(mkdirs()) }
        val context = object : ContextWrapper(base) { override fun getNoBackupFilesDir() = directory }
        try {
            val original = BotPushTarget("service", "bot", "thread", "event", "finished", "a".repeat(64))
            BotPushTapStore(context).offer(original)
            assertEquals(listOf(original), BotPushTapStore(context).all())
            val replacement = original.copy(authIdentity = "b".repeat(64))
            BotPushTapStore(context).offer(replacement)
            BotPushTapStore(context).forget(original)
            assertEquals(listOf(replacement), BotPushTapStore(context).all())
            BotPushTapStore(context).forget(replacement)
            assertTrue(BotPushTapStore(context).all().isEmpty())
        } finally {
            directory.listFiles()?.forEach { it.delete() }
            directory.delete()
        }
    }
}
