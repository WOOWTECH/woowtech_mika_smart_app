package com.wangzan101.mika.woowbot

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.*
import org.junit.Test

class BotNativeWorkspaceDownloadRequestTest {
    private val policy = BotNativeWorkspaceRoutes.POLICY
    private fun failure(block: () -> Unit): String {
        try { block(); fail("expected failure") } catch (e: BotNativeWorkspaceHttp.Failure) { return e.code }
        error("unreachable")
    }

    @Test fun preparesOnlyMessageBoundPostWithExactReference() {
        val reference = "檔案/包含\"引號.csv"
        val prepared = BotNativeWorkspaceDownloadRequest.prepare(policy, "thread_1", "msg-2", reference, false)
        assertEquals("/api/threads/thread_1/messages/msg-2/file", prepared.target)
        val body = Json.parseToJsonElement(prepared.body.toString(Charsets.UTF_8)).jsonObject
        assertEquals(setOf("path"), body.keys)
        assertEquals(reference, body.getValue("path").jsonPrimitive.content)
        assertFalse(prepared.toString().contains(reference))
    }

    @Test fun rejectsUrlsControlsInvalidUnicodeUnverifiedRoutesAndEntry() {
        fun prepare(ref: String) = BotNativeWorkspaceDownloadRequest.prepare(policy, "t", "m", ref, false)
        listOf("", "http://example.invalid/file", "HTTPS://example.invalid/file", "x\nfile", "x\u007ffile", "\uD800")
            .forEach { assertEquals("INVALID_REQUEST", failure { prepare(it) }) }
        assertEquals("INVALID_REQUEST", failure { prepare("檔".repeat(683)) })
        assertEquals("FORBIDDEN_ROUTE", failure { BotNativeWorkspaceDownloadRequest.prepare(null, "t", "m", "file", false) })
        assertEquals("FORBIDDEN_ROUTE", failure { BotNativeWorkspaceDownloadRequest.prepare(policy, "../t", "m", "file", false) })
        assertEquals("UNSUPPORTED_OPERATION", failure { BotNativeWorkspaceDownloadRequest.prepare(policy, "t", "m", "file", true) })
        assertNotNull(prepare("a".repeat(2048)))
    }
}
