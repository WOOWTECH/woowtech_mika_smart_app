package com.wangzan101.mika.woowbot

import java.io.File
import java.io.ByteArrayInputStream
import java.util.Base64
import java.security.MessageDigest
import java.net.InetAddress
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

private fun enc(b: ByteArray) = Base64.getEncoder().encodeToString(b)
private fun sha(b: ByteArray) = MessageDigest.getInstance("SHA-256").digest(b).joinToString("") { "%02x".format(it.toInt() and 255) }
private const val prefix = "/api/native-workspace/joint-release/v1"

private class SyntheticTransport(val input: BotJointReleaseVerifier.Input) : BotJointReleaseAcquisition.Transport {
    var calls = 0
    var assetCalls = 0
    var alter: (String, ByteArray) -> ByteArray = { _, b -> b }
    override fun get(origin: String, path: String, token: String, type: String, limit: Int, remainingMs: Long): ByteArray {
        calls++; check(origin == input.binding().origin && token == "synthetic-token" && remainingMs > 0)
        val base = "$prefix/${sha(input.joint)}"
        val bytes = when {
            path == prefix -> """{"v":1,"jointEnvelopeBase64":"${enc(input.joint)}","packageEnvelopeBase64":"${enc(input.envelope)}","profileDocumentBase64":"${enc(input.profile)}"}""".toByteArray()
            path == "$base/candidate.json" -> input.manifest
            path.startsWith("$base/sources/") -> checkNotNull(input.sources[path.substringAfterLast('/')])
            path == "$base/bootstrap-iife.js" -> checkNotNull(input.bootstrap)
            path.startsWith("$base/assets/") -> { assetCalls++; input.readAsset(path.removePrefix("$base/assets/")) }
            else -> error("unexpected route: $path")
        }
        check(type == if (path == prefix || path.endsWith("candidate.json")) "application/json" else "application/octet-stream")
        return alter(path, bytes.copyOf())
    }
}

fun main(args: Array<String>) {
    val fixture = BotJointReleaseFixture(File(args.single()).readBytes())
    var passed = 0
    fun test(name: String, block: () -> Unit) { try { block(); passed++ } catch (t: Throwable) { throw AssertionError(name, t) } }
    fun scenario(block: (BotJointReleaseVerifier.Input, SyntheticTransport, BotJointReleaseAcquisition.Config) -> Unit) {
        val input = fixture.input(0); val transport = SyntheticTransport(input)
        val config = BotJointReleaseAcquisition.Config({ BotJointReleaseAcquisition.Authority(input.binding(), "synthetic-token") }, input.clock, input.floor,
            input.keys, input.bundle, input.mode, transport)
        block(input, transport, config)
    }
    test("authority does not expose credential or identity in diagnostic text") { scenario { i, _, _ ->
        val rendered = BotJointReleaseAcquisition.Authority(i.binding(), "synthetic-token").toString()
        check(!rendered.contains("synthetic-token") && !rendered.contains(i.binding().sessionId) &&
            !rendered.contains(i.binding().environmentId))
    } }
    test("acquisition capacity remains bounded until work actually returns") { scenario { _, t, c ->
        val entered = CountDownLatch(2); val release = CountDownLatch(1); val calls = AtomicInteger()
        val pool = Executors.newFixedThreadPool(2)
        val blocking = object : BotJointReleaseAcquisition.Transport {
            override fun get(origin: String, path: String, token: String, type: String, limit: Int, remainingMs: Long): ByteArray {
                if (calls.incrementAndGet() <= 2) { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)) }
                return t.get(origin, path, token, type, limit, remainingMs)
            }
        }
        try {
            val first = pool.submit<BotJointReleaseVerifier.Result?> { BotJointReleaseAcquisition.acquire(c.copy(transport = blocking)) }
            val second = pool.submit<BotJointReleaseVerifier.Result?> { BotJointReleaseAcquisition.acquire(c.copy(transport = blocking)) }
            check(entered.await(5, TimeUnit.SECONDS))
            check(BotJointReleaseAcquisition.acquire(c.copy(transport = blocking)) == null && calls.get() == 2)
            release.countDown(); checkNotNull(first.get(10, TimeUnit.SECONDS)); checkNotNull(second.get(10, TimeUnit.SECONDS))
        } finally { release.countDown(); pool.shutdownNow() }
    } }
    test("timed-out noncooperative DNS stays bounded") {
        val entered = CountDownLatch(2); val release = CountDownLatch(1); val exited = CountDownLatch(2)
        val pool = Executors.newFixedThreadPool(2)
        val lookup: (String) -> InetAddress = {
            entered.countDown()
            try { while (release.count > 0) try { release.await() } catch (_: InterruptedException) {} }
            finally { exited.countDown() }
            InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1))
        }
        try {
            val a = pool.submit<Boolean> { runCatching { BotJointReleaseAcquisition.Https.resolve("fixture", 100, lookup) }.isFailure }
            val b = pool.submit<Boolean> { runCatching { BotJointReleaseAcquisition.Https.resolve("fixture", 100, lookup) }.isFailure }
            check(entered.await(5, TimeUnit.SECONDS)); check(a.get(2, TimeUnit.SECONDS) && b.get(2, TimeUnit.SECONDS))
            check(runCatching { BotJointReleaseAcquisition.Https.resolve("fixture", 100, lookup) }.isFailure)
        } finally { release.countDown(); check(exited.await(5, TimeUnit.SECONDS)); pool.shutdownNow() }
    }
    test("complete verified retrieval and exact routes") { scenario { _, t, c ->
        val result = checkNotNull(BotJointReleaseAcquisition.acquire(c)); check(t.assetCalls > 0)
        check(result.asset("web/index.html") != null && !result.productEnabled && result.operations.isEmpty())
    } }
    test("source modules retrieval") {
        val i = fixture.cases.indices.map { fixture.input(it) }.first { it.mode == "source-modules" && BotJointReleaseVerifier.verify(it) != null }
        val t = SyntheticTransport(i); checkNotNull(BotJointReleaseAcquisition.acquire(BotJointReleaseAcquisition.Config(
            { BotJointReleaseAcquisition.Authority(i.binding(), "synthetic-token") }, i.clock, i.floor, i.keys, i.bundle, i.mode, t)))
    }
    test("duplicate decoded discovery keys") { scenario { _, t, c ->
        t.alter = { path, bytes -> if (path == prefix) String(bytes).replace("\"v\":1", "\"v\":1,\"\\u0076\":1").toByteArray() else bytes }
        check(BotJointReleaseAcquisition.acquire(c) == null && t.calls == 1)
    } }
    test("unknown discovery key") { scenario { _, t, c ->
        t.alter = { path, bytes -> if (path == prefix) String(bytes).replace("\"v\":1", "\"v\":1,\"extra\":0").toByteArray() else bytes }
        check(BotJointReleaseAcquisition.acquire(c) == null && t.calls == 1)
    } }
    test("noncanonical base64") { scenario { _, t, c ->
        t.alter = { path, bytes -> if (path == prefix) String(bytes).replace("\"jointEnvelopeBase64\":\"", "\"jointEnvelopeBase64\":\" ").toByteArray() else bytes }
        check(BotJointReleaseAcquisition.acquire(c) == null && t.calls == 1)
    } }
    test("oversized discovery") { scenario { _, t, c -> t.alter = { _, _ -> ByteArray(131073) }; check(BotJointReleaseAcquisition.acquire(c) == null && t.calls == 1) } }
    test("bad manifest stops asset fetch") { scenario { _, t, c -> t.alter = { path, b -> if (path.endsWith("candidate.json")) b.apply { this[0] = 0 } else b }; check(BotJointReleaseAcquisition.acquire(c) == null && t.assetCalls == 0) } }
    test("tampered asset fails") { scenario { _, t, c -> t.alter = { path, b -> if (path.contains("/assets/") && b.isNotEmpty()) b.apply { this[0] = (this[0].toInt() xor 1).toByte() } else b }; check(BotJointReleaseAcquisition.acquire(c) == null && t.assetCalls > 0) } }
    test("wrong key stops assets") { scenario { _, t, c -> check(BotJointReleaseAcquisition.acquire(c.copy(keys = emptyMap())) == null && t.assetCalls == 0) } }
    test("floor rejects before assets") { scenario { _, t, c -> check(BotJointReleaseAcquisition.acquire(c.copy(floor = { 11 })) == null && t.assetCalls == 0) } }
    test("binding revision changed during transfer") { scenario { i, t, c -> check(BotJointReleaseAcquisition.acquire(c.copy(authority = { BotJointReleaseAcquisition.Authority(i.binding().copy(revision = if (t.calls > 0) i.binding().revision + 1 else i.binding().revision), "synthetic-token") })) == null && t.calls == 1) } }
    test("token changed during transfer") { scenario { i, t, c -> check(BotJointReleaseAcquisition.acquire(c.copy(authority = { BotJointReleaseAcquisition.Authority(i.binding(), if (t.calls > 0) "new-token" else "synthetic-token") })) == null && t.calls == 1) } }
    test("expired session before request") { scenario { i, t, c -> check(BotJointReleaseAcquisition.acquire(c.copy(clock = { i.binding().expiresAtMs })) == null && t.calls == 0) } }
    test("clock rollback") { scenario { i, t, c -> check(BotJointReleaseAcquisition.acquire(c.copy(clock = { i.clock() - if (t.calls > 0) 1 else 0 })) == null && t.calls == 1) } }
    test("transport failure stops") { scenario { _, t, c -> t.alter = { _, _ -> error("synthetic 401") }; check(BotJointReleaseAcquisition.acquire(c) == null && t.calls == 1) } }
    test("untrusted origin and token refused") { scenario { i, t, c ->
        check(BotJointReleaseAcquisition.acquire(c.copy(authority = { BotJointReleaseAcquisition.Authority(i.binding().copy(origin = "http://example.com"), "synthetic-token") })) == null)
        check(BotJointReleaseAcquisition.acquire(c.copy(authority = { BotJointReleaseAcquisition.Authority(i.binding(), "token\r\nCookie: x") })) == null && t.calls == 0)
    } }
    test("asset aggregate rejected before asset or source requests") { scenario { _, t, c ->
        t.alter = { path, b -> if (path.endsWith("candidate.json"))
            ("{\"files\":{" + (1..5).joinToString(",") { "\"web/a$it\":{\"bytes\":16777216}" } + "}}").toByteArray() else b }
        check(BotJointReleaseAcquisition.acquire(c) == null && t.assetCalls == 0 && t.calls == 2)
    } }
    test("asset response exceeds declared size") { scenario { _, t, c ->
        t.alter = { path, b -> if (path.contains("/assets/")) b + byteArrayOf(1) else b }
        check(BotJointReleaseAcquisition.acquire(c) == null && t.assetCalls == 1)
    } }
    fun response(text: String, limit: Int = 3) = BotJointReleaseAcquisition.Https.readResponse(
        ByteArrayInputStream(text.toByteArray(Charsets.US_ASCII)), "application/octet-stream", limit)
    val header = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n"
    test("bounded stream succeeds") { check(response(header + "Content-Length: 3\r\n\r\nabc").contentEquals("abc".toByteArray())) }
    test("missing length refused") { check(runCatching { response(header + "\r\nabc") }.isFailure) }
    test("length over budget refused") { check(runCatching { response(header + "Content-Length: 4\r\n\r\nabcd") }.isFailure) }
    test("truncated body refused") { check(runCatching { response(header + "Content-Length: 3\r\n\r\nab") }.isFailure) }
    test("redirect refused") { check(runCatching { response("HTTP/1.1 302 Found\r\nLocation: https://elsewhere.invalid\r\nContent-Length: 0\r\n\r\n") }.isFailure) }
    test("ambiguous or encoded framing refused") {
        for (extra in listOf("Content-Length: 3\r\nContent-Length: 3\r\n", "Content-Length: 3\r\nTransfer-Encoding: chunked\r\n", "Content-Length: 3\r\nContent-Encoding: gzip\r\n", "Content-Length: 3\r\nSet-Cookie: x=y\r\n"))
            check(runCatching { response(header + extra + "\r\nabc") }.isFailure)
    }
    println("Synthetic acquisition: $passed tests passed; JVM only")
}
