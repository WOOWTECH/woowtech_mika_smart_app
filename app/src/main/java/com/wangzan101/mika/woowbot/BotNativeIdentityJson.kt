package com.wangzan101.mika.woowbot

import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets

/** Bounded identity JSON reader. It retains decoded-key duplicate evidence. */
internal object BotNativeIdentityJson {
    fun parse(bytes: ByteArray, maxBytes: Int): Any? {
        require(bytes.isNotEmpty() && bytes.size <= maxBytes)
        val text = StandardCharsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes)).toString()
        return Reader(text).parse()
    }

    private class Reader(private val s: String) {
        private var i = 0
        private fun ws() { while (i < s.length && s[i] in " \t\r\n") i++ }
        private fun take(c: Char): Boolean = if (i < s.length && s[i] == c) { i++; true } else false
        fun parse(): Any? { val v = value(0); ws(); require(i == s.length); return v }
        private fun value(depth: Int): Any? {
            require(depth <= 16); ws(); require(i < s.length)
            return when (s[i]) {
                '"' -> string()
                '{' -> {
                    i++; ws(); val result = linkedMapOf<String, Any?>()
                    if (!take('}')) while (true) {
                        ws(); val key = string(); require(!result.containsKey(key)); ws(); require(take(':'))
                        result[key] = value(depth + 1); ws()
                        if (take('}')) break
                        require(take(','))
                    }
                    result
                }
                '[' -> {
                    i++; ws(); val result = mutableListOf<Any?>()
                    if (!take(']')) while (true) {
                        result.add(value(depth + 1)); ws(); if (take(']')) break; require(take(','))
                    }
                    result
                }
                't' -> literal("true", true)
                'f' -> literal("false", false)
                'n' -> literal("null", null)
                in '0'..'9' -> {
                    val start = i
                    if (s[i++] != '0') while (i < s.length && s[i] in '0'..'9') i++
                    val value = s.substring(start, i).toLong(); require(value <= 9007199254740991L); value
                }
                else -> error("Invalid JSON")
            }
        }
        private fun literal(word: String, result: Any?): Any? { require(s.startsWith(word, i)); i += word.length; return result }
        private fun string(): String {
            require(take('"')); val out = StringBuilder()
            while (i < s.length) {
                val c = s[i++]
                if (c == '"') { val result = out.toString(); require(wellFormed(result)); return result }
                require(c.code >= 0x20)
                if (c != '\\') { out.append(c); continue }
                require(i < s.length)
                when (val escaped = s[i++]) {
                    '"', '\\', '/' -> out.append(escaped)
                    'b' -> out.append('\b'); 'f' -> out.append('\u000c'); 'n' -> out.append('\n')
                    'r' -> out.append('\r'); 't' -> out.append('\t')
                    'u' -> { require(i + 4 <= s.length); val hex = s.substring(i, i + 4); require(hex.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }); out.append(hex.toInt(16).toChar()); i += 4 }
                    else -> error("Invalid escape")
                }
            }
            error("Unterminated string")
        }
    }
    fun wellFormed(s: String): Boolean {
        var i = 0
        while (i < s.length) {
            val c = s[i++]
            if (Character.isHighSurrogate(c)) { if (i == s.length || !Character.isLowSurrogate(s[i++])) return false }
            else if (Character.isLowSurrogate(c)) return false
        }
        return true
    }
}
