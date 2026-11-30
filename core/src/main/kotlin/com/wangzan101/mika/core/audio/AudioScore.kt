package com.wangzan101.mika.core.audio

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull

/** Offline note synthesis. This creates simple instrumental tones, not a text-to-music model. */
internal object AudioScore {
    private const val RATE = 22050
    private const val MAX_DURATION_MS = 180_000
    private const val MAX_WORK = 40_000_000L
    private data class Note(val start: Int, val duration: Int, val pitch: Int, val velocity: Double, val instrument: String)

    fun render(input: JsonObject): ByteArray {
        val duration = input.int("durationMs") ?: throw IllegalArgumentException("durationMs is required")
        require(duration in 1000..MAX_DURATION_MS) { "durationMs must be 1000–180000" }
        val repeat = input.int("repeatMs") ?: 0
        require(repeat == 0 || repeat in 100..duration) { "repeatMs must be zero or fit within the audio" }
        val nodes = input["notes"] as? JsonArray ?: throw IllegalArgumentException("notes are required")
        require(nodes.size in 1..500) { "provide 1–500 notes" }
        val notes = nodes.map { node ->
            val n = node as? JsonObject ?: throw IllegalArgumentException("each note must be an object")
            val start = n.int("startMs") ?: throw IllegalArgumentException("note startMs is required")
            val length = n.int("durationMs") ?: throw IllegalArgumentException("note durationMs is required")
            val pitch = n.int("midi") ?: throw IllegalArgumentException("note midi is required")
            val velocity = if ("velocity" !in n) 0.5 else
                (n["velocity"] as? JsonPrimitive)?.doubleOrNull ?: throw IllegalArgumentException("note velocity must be a number")
            val instrument = (n["instrument"] as? JsonPrimitive)?.contentOrNull ?: "sine"
            require(start in 0 until duration && length in 20..10_000 && pitch in 24..96 && velocity.isFinite() && velocity in 0.0..1.0)
            require(repeat == 0 || start < repeat) { "note startMs must be within one repeat" }
            require(instrument in setOf("sine", "warm", "bright")) { "unknown instrument" }
            Note(start, length, pitch, velocity, instrument)
        }
        val size = (duration.toLong() * RATE / 1000).toInt()
        var work = 0L
        for (n in notes) {
            val count = if (repeat == 0) 1 else (duration - 1 - n.start) / repeat + 1
            work += count.toLong() * n.duration * RATE / 1000
        }
        require(work <= MAX_WORK) { "score is too complex; use fewer or shorter notes" }
        val audio = FloatArray(size)
        for (n in notes) {
            val frequency = 440.0 * 2.0.pow((n.pitch - 69) / 12.0)
            var startMs = n.start
            while (startMs < duration) {
                val first = (startMs.toLong() * RATE / 1000).toInt()
                val length = min((n.duration.toLong() * RATE / 1000).toInt(), size - first)
                val attack = min(RATE / 100, length / 2).coerceAtLeast(1)
                val release = min(RATE / 15, length / 2).coerceAtLeast(1)
                for (i in 0 until length) {
                    val phase = 2.0 * PI * frequency * i / RATE
                    val sound = when (n.instrument) {
                        "warm" -> (sin(phase) + 0.32 * sin(2 * phase) + 0.12 * sin(3 * phase)) / 1.44
                        "bright" -> (sin(phase) + 0.5 * sin(3 * phase) + 0.2 * sin(5 * phase)) / 1.7
                        else -> sin(phase)
                    }
                    val envelope = min(1.0, min(i.toDouble() / attack, (length - i - 1).toDouble() / release))
                    audio[first + i] += (sound * envelope * n.velocity * 0.25).toFloat()
                }
                if (repeat == 0) break
                startMs += repeat
            }
        }
        val out = ByteBuffer.allocate(44 + size * 2).order(ByteOrder.LITTLE_ENDIAN)
        out.put("RIFF".toByteArray()); out.putInt(36 + size * 2); out.put("WAVEfmt ".toByteArray())
        out.putInt(16); out.putShort(1); out.putShort(1); out.putInt(RATE); out.putInt(RATE * 2)
        out.putShort(2); out.putShort(16); out.put("data".toByteArray()); out.putInt(size * 2)
        audio.forEach { out.putShort((it.coerceIn(-1f, 1f) * 32767).toInt().toShort()) }
        return out.array()
    }

    private fun JsonObject.int(key: String): Int? = (this[key] as? JsonPrimitive)?.intOrNull
}
