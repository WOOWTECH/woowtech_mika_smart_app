package com.wangzan101.mika.woowbot

import org.junit.Assert.assertEquals
import org.junit.Test
import kotlinx.serialization.json.*

class BotNativeWorkspaceFilenameTest {
    @Test fun parsesSafeNamesAndPrefersUtf8Extended() {
        fun name(header: String) = BotNativeWorkspaceFilename.fromContentDisposition(listOf(header))
        assertEquals("document.csv", name("attachment; filename=\"document.csv\""))
        assertEquals("渥屋.csv", name("attachment; filename=old.csv; filename*=UTF-8''%E6%B8%A5%E5%B1%8B.csv"))
        assertEquals("one;two.csv", name("attachment; filename=\"one;two.csv\""))
    }
    @Test fun rejectsDangerousAmbiguousAndMalformedHeaders() {
        val headers = listOf("attachment; filename=../secret", "attachment; filename=one; filename=two", "attachment; filename*=UTF-8''%FF", "attachment; filename*=UTF-8''%2Fsecret", "attachment; filename=\"..\"", "attachment; filename=\"a\nname\"", "attachment; filename*=UTF-8''%GG", "attachment; filename*=UTF-8''%C2%85")
        headers.forEach { assertEquals("download", BotNativeWorkspaceFilename.fromContentDisposition(listOf(it))) }
        assertEquals("download", BotNativeWorkspaceFilename.fromContentDisposition(emptyList()))
        assertEquals("download", BotNativeWorkspaceFilename.fromContentDisposition(listOf("attachment; filename=a", "attachment; filename=b")))
    }
    @Test fun matchesSharedHaFilenameVectors() {
        val input = javaClass.classLoader!!.getResourceAsStream("woowbot/download-filename-vectors.json")!!.bufferedReader().use { it.readText() }
        val vectors = Json.parseToJsonElement(input).jsonObject.getValue("vectors").jsonArray
        assertEquals(53, vectors.size)
        vectors.forEach { value ->
            val row = value.jsonObject
            val header = row.getValue("header")
            val values = if (header is JsonNull) emptyList() else listOf(header.jsonPrimitive.content)
            assertEquals(row.getValue("id").jsonPrimitive.content, row.getValue("expected").jsonPrimitive.content,
                BotNativeWorkspaceFilename.fromContentDisposition(values))
        }
    }
}
