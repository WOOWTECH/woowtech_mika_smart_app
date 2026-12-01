package com.wangzan101.mika.woowbot

import android.content.Context
import java.io.File
import java.nio.file.Files
import java.lang.reflect.Modifier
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
            "new-stage-duplicate" -> {
                val base = dir.resolve("woowbot-native-connections.enc")
                Files.copy(base.toPath(), dir.resolve("woowbot-native-connections.enc.staging").toPath())
            }
            "old-read-unconfirmed" -> assertTrue(store.visible().size == 1)
            "new-read-blocked" -> {
                val failure = runCatching { store.visible() }.exceptionOrNull()
                assertEquals("BotNativeStoreRecoveryRequired", failure?.javaClass?.simpleName)
            }
            "new-archive-duplicate" -> {
                val base = dir.resolve("woowbot-native-connections.enc")
                val before = base.readBytes()
                val inspect = store.javaClass.declaredMethods.single { it.name.startsWith("inspectDuplicateStage") && Modifier.isPublic(it.modifiers) }
                val reviewed = requireNotNull(inspect.invoke(store))
                val archive = store.javaClass.declaredMethods.single { it.name.startsWith("archiveDuplicateStage") && Modifier.isPublic(it.modifiers) }
                archive.invoke(store, reviewed)
                assertTrue(before.contentEquals(base.readBytes()))
            }
            "old-read-archived" -> {
                assertTrue(store.visible().size == 1)
                assertTrue(store.retired().size == 1)
                assertTrue(dir.listFiles()!!.any { it.name.startsWith("woowbot-native-archive-") })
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
