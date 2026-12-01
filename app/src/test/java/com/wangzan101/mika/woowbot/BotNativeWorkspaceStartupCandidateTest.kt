package com.wangzan101.mika.woowbot

import java.security.MessageDigest
import java.util.Base64
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class BotNativeWorkspaceStartupCandidateTest {
    private val candidate = BotNativeWorkspaceStartupCandidate
    private val client = Json.parseToJsonElement("[\"client\"]")
    private fun request(path: String, method: String = "GET", body: ByteArray? = null): JsonObject = buildJsonObject {
        put("op", "request"); put("method", method); put("path", path)
        if (body != null) { put("contentType", "application/json"); put("bodyBase64", Base64.getEncoder().encodeToString(body)) }
    }
    private fun rejected(code: String, block: () -> Unit) {
        try { block(); fail("expected $code") } catch (e: BotNativeWorkspaceStartupCandidate.Failure) { assertEquals(code, e.code) }
    }

    @Test fun matchesAllHaVectorsAndPreservesBodyBytes() {
        val bytes = requireNotNull(javaClass.classLoader!!.getResourceAsStream("woow-native-workspace-startup-client-v0.1-vectors.json")).use { it.readBytes() }
        assertEquals(55887, bytes.size)
        assertEquals("5c5ee2f020afccf605ab2268716fab5daafe526f01a35a932ee088eb5d1fc740", MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) })
        val root = Json.parseToJsonElement(bytes.toString(Charsets.UTF_8)).jsonObject
        assertEquals(candidate.POLICY, root.getValue("policy").jsonPrimitive.content)
        val cases = root.getValue("cases").jsonArray
        assertEquals(108, cases.size)
        cases.forEach { element ->
            val case = element.jsonObject; val name = case.getValue("name").jsonPrimitive.content
            val expected = case.getValue("expected").jsonObject
            try {
                val result = candidate.prepare(case["policy"]?.jsonPrimitive?.contentOrNull, case["request"], case["nativeScopes"])
                assertTrue(name, expected.getValue("ok").jsonPrimitive.boolean)
                assertEquals(name, expected.getValue("canonicalPath").jsonPrimitive.content, result.canonicalPath)
                val body = case.getValue("request").jsonObject["bodyBase64"]?.jsonPrimitive?.contentOrNull
                if (body == null) assertNull(name, result.body) else assertArrayEquals(name, Base64.getDecoder().decode(body), result.body)
            } catch (e: BotNativeWorkspaceStartupCandidate.Failure) {
                assertFalse(name, expected.getValue("ok").jsonPrimitive.boolean)
                assertEquals(name, expected.getValue("code").jsonPrimitive.content, e.code)
            }
        }
    }

    @Test fun refusesAmbiguousInputsAndNeverExpandsCore() {
        val path = "/api/presence/active"
        listOf("{\"source\":\"phone\",}", "{\"source\":\"phone\",\"source\":\"desktop\"}",
            "{\"source\":\"phone\",\"\\u0073ource\":\"desktop\"}", "{\"source\":\"phone\",\"x\":{}}",
            "{\"source\":\"phone\"} trailing", "{\"source\":\"phone\",\"language\":null}")
            .forEach { body -> rejected("INVALID_REQUEST") { candidate.prepare(candidate.POLICY, request(path, "POST", body.toByteArray()), client) } }
        val admin = Json.parseToJsonElement("[\"client\",\"admin\"]")
        rejected("PROJECTION_REQUIRED") { candidate.prepare(candidate.POLICY, request("/api/config"), admin) }
        listOf("/api/connectors/connected", "/api/instances", "/api/live/call", "/api/window-prefs")
            .forEach { p -> listOf("GET", "PUT", "POST").forEach { m -> rejected("FORBIDDEN_ROUTE") { candidate.prepare(candidate.POLICY, request(p, m), admin) } } }
        rejected("FORBIDDEN_ROUTE") { candidate.prepare(candidate.POLICY, request("/api/bots"), client) }
        assertFalse(BotNativeWorkspaceRoutes.allows(BotNativeWorkspaceRoutes.POLICY, "request", "GET", "/api/themes/active", null))
        assertFalse(BotNativeWorkspaceRoutes.allows(candidate.POLICY, "request", "GET", "/api/bots", null))
    }
}
