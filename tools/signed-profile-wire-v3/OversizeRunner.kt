package com.wangzan101.mika.woowbot

import java.io.File
import java.util.Base64

/** Run in a small heap with ExitOnOutOfMemoryError: copying the 64 MiB input would terminate the JVM. */
@Suppress("UNCHECKED_CAST")
fun main(args: Array<String>) {
    fun obj(v: Any?) = v as Map<String, Any?>
    val fixture = obj(BotProfileJson.parse(File(args.single()).readBytes(), 500000))
    val defaults = obj(fixture["defaults"]); val session = obj(defaults["session"])
    val decoder = Base64.getDecoder()
    fun decode(v: Any?) = decoder.decode(v as String)
    val input = BotSignedProfileVerifier.Inputs(defaults["origin"] as String,
        BotSignedProfileVerifier.NativeSession(session["origin"] as String, session["environmentId"] as String,
            session["kind"] as String, session["via"] as String, (session["scopes"] as List<*>).map { it as String }),
        mapOf(fixture["keyId"] as String to decode(fixture["publicKeySPKIBase64"])),
        defaults["minimumReleaseCounter"] as Long, defaults["now"] as Long, true,
        defaults["requiredBootstrapMode"] as String, obj(defaults["assetsBase64"]).mapValues { decode(it.value) },
        ByteArray(64 * 1024 * 1024))
    val document = decode(obj((fixture["cases"] as List<*>).first())["documentBase64"])
    check(BotSignedProfileVerifier.verify(document, input) == null)
    println("PASS 64 MiB bootstrap rejected without copy under 96 MiB heap")
}
