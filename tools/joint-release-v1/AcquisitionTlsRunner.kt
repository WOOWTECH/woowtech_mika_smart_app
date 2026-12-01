package com.wangzan101.mika.woowbot

fun main(args: Array<String>) {
    val port = args[0].toInt()
    val transport = BotJointReleaseAcquisition.Https
    val prefix = "/api/native-workspace/joint-release/v1"
    fun fetch(host: String, path: String = prefix, timeoutMs: Long = 5000) = transport.get(
        "https://$host:$port", path, "synthetic-token", "application/octet-stream", 3, timeoutMs,
    )
    if (args.getOrNull(1) == "untrusted") {
        check(runCatching { fetch("fixture.localhost") }.exceptionOrNull() is javax.net.ssl.SSLHandshakeException)
        println("Candidate direct TLS: untrusted certificate refused; JVM loopback only")
        return
    }
    check(fetch("fixture.localhost").contentEquals("abc".toByteArray()))
    check(runCatching { fetch("wrong.localhost") }.exceptionOrNull() is javax.net.ssl.SSLHandshakeException)
    check(runCatching { fetch("fixture.localhost", "$prefix/redirect") }.isFailure)
    check(runCatching { fetch("fixture.localhost", "$prefix/truncated") }.isFailure)
    val before = System.nanoTime()
    check(runCatching { fetch("fixture.localhost", "$prefix/slow", 250) }.isFailure)
    check((System.nanoTime() - before) < 3_000_000_000L)
    println("Candidate direct TLS: success, hostname mismatch, redirect, truncation and deadline checks passed; JVM loopback only")
}
