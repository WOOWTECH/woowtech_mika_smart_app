package com.wangzan101.mika.woowbot

import android.content.ContextWrapper
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.UUID

/** Uses an isolated test directory; it never reads or changes the user's connections. */
@RunWith(AndroidJUnit4::class)
class BotNativeStoreDeviceTest {
    @Test fun encryptedConnectionSurvivesStoreRecreation() {
        val target = InstrumentationRegistry.getInstrumentation().targetContext
        val directory = File(target.cacheDir, "native-store-test-${UUID.randomUUID()}").apply { check(mkdirs()) }
        val isolated = object : ContextWrapper(target) {
            override fun getNoBackupFilesDir(): File = directory
        }
        val token = "fixture-token-only-287194"
        val session = """{"id":"fixture-session-287194"}"""
        try {
            val before = BotNativeStore(isolated)
            assertEquals(emptyList<BotNativeConnection>(), before.all())
            val pending = before.add("https://pairing.example", BotPairingSession(token, session), verified = false)
            assertEquals(emptyList<BotNativeConnection>(), before.visible())
            assertEquals(pending.id, before.all().single().id)
            assertEquals(pending.id, BotNativeStore(isolated).pending().single().id)
            val added = before.verify(pending)!!
            assertEquals(emptyList<BotNativeConnection>(), before.pending())
            assertEquals(added.id, before.visible().single().id)
            val bytes = File(directory, "woowbot-native-connections.enc").readBytes().toString(Charsets.ISO_8859_1)
            assertFalse(bytes.contains(token))
            assertFalse(bytes.contains("fixture-session-287194"))
            val after = BotNativeStore(isolated).all().single()
            assertEquals(added.id, after.id)
            assertEquals("https://pairing.example", after.origin)
            assertEquals(token, after.token)
            assertEquals(session, after.session)
        } finally {
            directory.deleteRecursively()
        }
    }
}
