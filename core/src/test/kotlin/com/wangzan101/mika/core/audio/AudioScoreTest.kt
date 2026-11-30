package com.wangzan101.mika.core.audio

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.Test
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue

class AudioScoreTest {
    @Test fun rendersTwoMinutesOfAudibleWavAndRepeatsThePattern() {
        val score = Json.parseToJsonElement("""{"durationMs":120000,"repeatMs":20000,"notes":[{"startMs":0,"durationMs":500,"midi":69,"velocity":0.7}]}""").jsonObject
        val bytes = AudioScore.render(score)
        assertEquals("RIFF", bytes.copyOfRange(0, 4).decodeToString())
        assertEquals("WAVE", bytes.copyOfRange(8, 12).decodeToString())
        val header = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        assertEquals(22050, header.getInt(24))
        assertEquals(44 + 120 * 22050 * 2, bytes.size)
        assertTrue(bytes.copyOfRange(44, 44 + 22050).any { it != 0.toByte() })
        val patternBytes = 20 * 22050 * 2
        assertArrayEquals(bytes.copyOfRange(44, 44 + 22050), bytes.copyOfRange(44 + patternBytes, 44 + patternBytes + 22050))
    }

    @Test fun refusesExcessiveDurationAndWork() {
        val long = Json.parseToJsonElement("""{"durationMs":180001,"notes":[{"startMs":0,"durationMs":100,"midi":60}]}""").jsonObject
        assertThrows(IllegalArgumentException::class.java) { AudioScore.render(long) }
        val dense = Json.parseToJsonElement("""{"durationMs":180000,"repeatMs":100,"notes":[{"startMs":0,"durationMs":10000,"midi":60}]}""").jsonObject
        assertThrows(IllegalArgumentException::class.java) { AudioScore.render(dense) }
    }
}
