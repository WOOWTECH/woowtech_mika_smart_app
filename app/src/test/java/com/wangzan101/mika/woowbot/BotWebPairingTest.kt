package com.wangzan101.mika.woowbot

import org.junit.Assert.*
import org.junit.Test
import java.util.UUID

class BotWebPairingTest {
    private val nativeId = UUID.randomUUID().toString()
    private class Memory : BotServiceRegistry.Storage {
        var value: String? = null
        var fail = false
        override fun read() = value
        override fun write(value: String) { check(!fail); this.value = value }
    }

    @Test fun invitationRequiresStrictSupportedShapeAndOrigin() {
        val link = "openmausbot://pair?address=https%3A%2F%2Fbot.example&code=ABCDEF-123456"
        val origin = BotWebPairing.origin(link)
        assertEquals("https://bot.example", origin.value)
        assertEquals("https://bot.example/pair#code=ABCDEF-123456", BotPairingQr.validate(link, origin))
        assertThrows(IllegalArgumentException::class.java) { BotPairingQr.validate(link, BotOrigin.parse("https://other.example")) }
        listOf("https://bot.example/pair?code=ABCDEF", "openmausbot://pair?address=https%3A%2F%2Fbot.example&code=ABCDEF&redirect=bad",
            "http://bot.example/pair#code=ABCDEF", "https://user@bot.example/pair#code=ABCDEF").forEach {
            assertTrue(runCatching { BotWebPairing.origin(it) }.isFailure)
        }
    }

    @Test fun pairingHistoryRouteIsExcludedEvenAfterFragmentIsRemoved() {
        assertTrue(BotWebPairing.isPairingRoute("https://bot.example/pair#code=ABCDEF"))
        assertTrue(BotWebPairing.isPairingRoute("https://bot.example/pair/"))
        assertTrue(BotWebPairing.isPairingRoute("https://bad host/"))
        assertFalse(BotWebPairing.isPairingRoute("https://bot.example/"))
    }

    @Test fun handoffConsumesBeforeUseAndBindsToService() {
        val ticket = BotWebPairingHandoff.put("first", "secret")
        assertNotEquals("secret", ticket)
        assertNull(BotWebPairingHandoff.take(ticket, "other"))
        assertNull(BotWebPairingHandoff.take(ticket, "first"))
        val next = BotWebPairingHandoff.put("first", "secret")
        assertEquals("secret", BotWebPairingHandoff.take(next, "first"))
        assertNull(BotWebPairingHandoff.take(next, "first"))
        val discarded = BotWebPairingHandoff.put("first", "secret")
        BotWebPairingHandoff.discard(discarded)
        assertNull(BotWebPairingHandoff.take(discarded, "first"))
        val replaced = BotWebPairingHandoff.put("first", "secret")
        BotWebPairingHandoff.put("other", "other-secret")
        assertNull(BotWebPairingHandoff.take(replaced, "first"))
    }

    @Test fun nativeAssociationIsStableIsolatedAndNeverMatchesByOrigin() {
        val storage = Memory()
        val registry = BotServiceRegistry(storage)
        val existing = registry.add("Existing", "https://bot.example")
        val web = registry.webForNative(nativeId, "https://bot.example")
        assertNotEquals(existing.profileId, web.profileId)
        assertEquals(web, registry.webForNative(nativeId, "https://bot.example"))
        assertEquals(web, BotServiceRegistry(storage).webForNative(nativeId, "https://bot.example"))
        assertThrows(IllegalArgumentException::class.java) { registry.webForNative(nativeId, "https://other.example") }
        val other = registry.webForNative(UUID.randomUUID().toString(), "https://bot.example")
        assertNotEquals(web.profileId, other.profileId)
        assertEquals(3, registry.state.value.services.size)
        assertFalse(storage.value!!.contains("secret"))
    }

    @Test fun failedNativeProfileWriteDoesNotPublishOrCreateRepeatedProfiles() {
        val storage = Memory()
        val registry = BotServiceRegistry(storage)
        storage.fail = true
        assertThrows(IllegalStateException::class.java) { registry.webForNative(nativeId, "https://bot.example") }
        assertTrue(registry.state.value.services.isEmpty())
        storage.fail = false
        val recovered = registry.webForNative(nativeId, "https://bot.example")
        assertEquals(recovered, registry.webForNative(nativeId, "https://bot.example"))
        assertEquals(1, registry.state.value.services.size)
    }
}
