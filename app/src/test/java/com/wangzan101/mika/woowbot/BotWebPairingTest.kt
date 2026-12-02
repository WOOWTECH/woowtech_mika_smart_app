package com.wangzan101.mika.woowbot

import org.junit.Assert.*
import org.junit.Test

class BotWebPairingTest {
    private val origin = BotOrigin.parse("https://bot.example")
    @Test fun linkAndManualOnlyProduceTheChosenWebsitePairPage() {
        val fromQr = BotWebPairing.link("openmausbot://pair?address=https%3A%2F%2Fbot.example&code=ABCDEF-123456")
        assertEquals("https://bot.example/pair#code=ABCDEF-123456", fromQr.targetFor(origin))
        assertEquals("https://bot.example/pair#code=ABCDEF-123456", BotWebPairing.manual(origin.value, "ABCDEF-123456").targetFor(origin))
        assertThrows(IllegalArgumentException::class.java) { fromQr.targetFor(BotOrigin.parse("https://other.example")) }
        assertFalse(fromQr.toString().contains("ABCDEF"))
    }
    @Test fun rejectsUnsafeAndAmbiguousLinks() {
        listOf("openmausbot://pair?address=https%3A%2F%2Fbot.example&code=ABCDEF&code=123456",
            "openmausbot://pair?address=https%3A%2F%2Fbot.example&code=ABCDEF&redirect=x",
            "https://user@bot.example/pair#code=ABCDEF", "http://bot.example/pair#code=ABCDEF",
            "https://bot.example/pair?code=ABCDEF", "https://bot.example/pair#code=ABCDEF&x=y",
            "https://bot.example/other#code=ABCDEF").forEach {
            assertTrue("Unsafe link accepted", runCatching { BotWebPairing.link(it) }.isFailure)
        }
    }
    @Test fun handoffIsSingleUseAndWrongServiceConsumesIt() {
        val pairing = BotWebPairing.manual(origin.value, "ABCDEF-123456")
        BotWebPairingHandoff.put("service-a", pairing)
        assertNull(BotWebPairingHandoff.take("service-b"))
        assertNull(BotWebPairingHandoff.take("service-a"))
        BotWebPairingHandoff.put("service-a", pairing)
        assertSame(pairing, BotWebPairingHandoff.take("service-a"))
        assertNull(BotWebPairingHandoff.take("service-a"))
    }
    @Test fun nativeMappingPersistsWithoutMergingSameOriginOrStoringSecrets() {
        val storage = object : BotServiceRegistry.Storage {
            var data: String? = null
            override fun read() = data
            override fun write(value: String) { data = value }
        }
        val registry = BotServiceRegistry(storage)
        val existing = registry.add("Other account", origin.value)
        val nativeId = "b6ae5f42-605b-43ec-9ad5-9c64e19886b8"
        val web = registry.webForNative(nativeId, origin.value)
        assertNotEquals(existing.profileName, web.profileName)
        assertEquals(web, registry.webForNative(nativeId, origin.value))
        assertEquals(web, BotServiceRegistry(storage).webForNative(nativeId, origin.value))
        assertThrows(IllegalArgumentException::class.java) { registry.webForNative(nativeId, "https://other.example") }
        assertFalse(storage.data!!.contains("ABCDEF"))
    }
    @Test fun failedNativeMappingWriteDoesNotPublishAProfile() {
        val storage = object : BotServiceRegistry.Storage {
            override fun read(): String? = null
            override fun write(value: String) { throw IllegalStateException("storage unavailable") }
        }
        val registry = BotServiceRegistry(storage)
        assertThrows(IllegalStateException::class.java) {
            registry.webForNative("b6ae5f42-605b-43ec-9ad5-9c64e19886b8", origin.value)
        }
        assertTrue(registry.state.value.services.isEmpty())
    }
}
