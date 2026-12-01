package com.wangzan101.mika.woowbot

import android.content.Context
import java.io.File
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.Assert.*
import org.junit.Test

/** Executed in separately compiled old and new JVMs against the same synthetic directory. */
class CompatibilityFixture {
    @Test fun exercise() {
        val dir = File(requireNotNull(System.getenv("NATIVE_COMPAT_DIR")))
        val store = BotNativeStore(Context(dir))
        when (requireNotNull(System.getenv("NATIVE_COMPAT_PHASE"))) {
            "old-init" -> store.add("https://fixture.example", BotPairingSession("fixture-a", "{}"), verified = false)
            "new-update" -> {
                val pending = store.pending().single()
                assertNotNull(store.verify(pending))
                val second = store.add("https://fixture.example", BotPairingSession("fixture-b", "{}"))
                assertNotNull(store.retire(second.id))
            }
            "old-read" -> {
                assertTrue(store.visible().size == 1)
                assertTrue(store.retired().size == 1)
            }
            "full-init" -> {
                val first = BotNativeConnection("fixture", "https://fixture.example", "fixture", "")
                val size = Json.encodeToString(listOf(first)).toByteArray().size
                val full = first.copy(session = "x".repeat(512 * 1024 - size))
                dir.resolve("woowbot-native-connections.enc").writeBytes(Json.encodeToString(listOf(full)).toByteArray())
                assertTrue(store.pending().size == 1)
            }
            "full-update" -> {
                val before = dir.resolve("woowbot-native-connections.enc").readBytes()
                val entry = store.pending().single()
                assertTrue(runCatching { store.verify(entry) }.isFailure)
                assertTrue(runCatching { store.retire(entry.id) }.isFailure)
                assertTrue(before.contentEquals(dir.resolve("woowbot-native-connections.enc").readBytes()))
            }
            "full-read" -> assertTrue(store.pending().size == 1)
            "compact-create" -> assertNotNull(store.verify(store.pending().single()))
            "old-reject-compact" -> {
                val failure = runCatching { store.all() }.exceptionOrNull()
                assertTrue(failure?.javaClass?.simpleName == "JsonDecodingException")
            }
            else -> error("unknown fixture phase")
        }
    }
}
