package com.wangzan101.mika.woowbot

import java.security.MessageDigest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BotNativeWorkspaceRoutesTest {
    private fun allowed(op: String, method: String, path: String, type: String? = null) =
        BotNativeWorkspaceRoutes.allows(BotNativeWorkspaceRoutes.POLICY, op, method, path, type)

    @Test fun matchesHaSharedV12Vectors() {
        val bytes = requireNotNull(javaClass.classLoader!!.getResourceAsStream("woow-native-workspace-core-v1.2-vectors.json")).use { it.readBytes() }
        assertEquals(15689, bytes.size)
        assertEquals("af91d62b6edfecc73a33d80bc0bed72568908da34abdab7e923718d54331f705",
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) })
        val root = Json.parseToJsonElement(bytes.toString(Charsets.UTF_8)).jsonObject
        assertEquals(BotNativeWorkspaceRoutes.POLICY, root.getValue("policy").jsonPrimitive.content)
        val vectors = root.getValue("vectors").jsonArray
        assertEquals(80, vectors.size)
        vectors.forEach { element ->
            val vector = element.jsonObject
            fun field(key: String) = vector.getValue(key).jsonPrimitive.contentOrNull
            assertEquals(field("name"), vector.getValue("expected").jsonPrimitive.boolean,
                BotNativeWorkspaceRoutes.allows(field("verifiedPolicy"), field("op")!!, field("method")!!,
                    field("target")!!, field("contentType")))
        }
    }

    @Test fun permitsOnlyDocumentedCoreOperations() {
        listOf("/api/auth/session", "/api/health", "/api/edition", "/api/brand", "/api/team-map", "/api/notifications",
            "/api/inbox", "/api/inbox/count", "/api/bots?messages=50", "/api/bots/bot_1",
            "/api/threads/t-1/messages?before=abc&limit=500", "/api/search?q=%E6%B8%AC%E8%A9%A6&limit=1")
            .forEach { assertTrue(it, allowed("request", "GET", it)) }
        listOf("/api/bots/bot_1/messages", "/api/bots/bot_1/read", "/api/bots/bot_1/interrupt",
            "/api/notifications/read-all", "/api/notifications/nt-1/read", "/api/inbox/read-all", "/api/inbox/a/done")
            .forEach { assertTrue(it, allowed("request", "POST", it, "application/json; charset=UTF-8")) }
        assertTrue(allowed("events.open", "GET", "/api/events?screens=off&frames=thread&window=1"))
        assertTrue(allowed("upload.open", "POST", "/api/files?name=test.csv&uploadId=12345678-1234-1234-1234-123456789abc", "text/csv"))
        assertTrue(allowed("download.open", "POST", "/api/threads/t/messages/m/file", "application/json"))
        assertTrue(allowed("logout", "POST", "/api/auth/logout", "application/json"))
    }

    @Test fun rejectsRoutesMethodsAndCapabilitiesOutsideTheSubset() {
        assertFalse(BotNativeWorkspaceRoutes.allows(null, "request", "GET", "/api/bots", null))
        assertFalse(BotNativeWorkspaceRoutes.allows("unverified", "request", "GET", "/api/bots", null))
        listOf("/api/internal/anything", "/api/auth/pair", "/api/auth/session/list", "/api/attachments", "/api/bots/" + "x".repeat(129),
            "https://bot.example/api/bots", "//bot.example/api/bots", "/api/../api/bots", "/api/%62ots", "/api/bots#fragment",
            "/api/bots\\x", "/api/bots?", "/api/bots?token=secret", "/api/bots?messages=501", "/api/bots?messages=1&messages=2",
            "/api/bots?messages=%ZZ", "/api/bots?messages=1&%6dessages=2", "/api/search?q=%C3%28", "/api/search?q=%00")
            .forEach { assertFalse(it, allowed("request", "GET", it)) }
        assertFalse(allowed("request", "HEAD", "/api/bots"))
        assertFalse(allowed("request", "GET", "/api/bots", "application/json"))
        assertFalse(allowed("request", "POST", "/api/bots/a/messages", "text/plain"))
        assertFalse(allowed("request", "POST", "/api/bots/a/messages", "application/json; charset=latin1"))
        assertFalse(allowed("request", "POST", "/api/auth/logout", "application/json"))
        assertFalse(allowed("events.open", "GET", "/api/events?screens=off&frames=thread&ticket=x"))
        assertFalse(allowed("events.open", "GET", "/api/events?screens=off"))
        assertFalse(allowed("events.open", "GET", "/api/events?screens=off&frames=thread&window=2"))
        assertFalse(allowed("upload.open", "POST", "/api/files?name=a%2Fb&uploadId=12345678-1234-1234-1234-123456789abc", "text/csv"))
        assertFalse(allowed("upload.open", "POST", "/api/files?name=a&uploadId=12345678-1234-1234-1234-123456789abc", "text/html"))
    }

    @Test fun queryIsStrictlyBoundedAndDecodedOnce() {
        assertTrue(allowed("request", "GET", "/api/search?q=one+two"))
        assertFalse(allowed("request", "GET", "/api/search?q=" + "a".repeat(513)))
        assertFalse(allowed("request", "GET", "/api/search?q=" + "a".repeat(2049)))
        assertFalse(allowed("request", "GET", "/api/search?q=hello&"))
        assertFalse(allowed("request", "GET", "/api/search?q=hello&limit"))
        assertFalse(allowed("request", "GET", "/api/search?q=hello&limit=0"))
        assertFalse(allowed("request", "GET", "/api/search?q=hello&limit=101"))
        assertFalse(allowed("request", "GET", "/api/search?q=hello&limit=1&limit=2"))
        assertFalse(allowed("request", "GET", "/api/search?q=%+F"))
        assertFalse(allowed("request", "GET", "/api/search?q=%-F"))
    }
}
