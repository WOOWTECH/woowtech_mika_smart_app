package com.wangzan101.mika.woowbot

import java.io.ByteArrayInputStream
import java.security.MessageDigest
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue

/** Synthetic check run within vector 01; this is neither network nor product authorization. */
internal fun jointAcquisitionDeviceChecks(input: BotJointReleaseVerifier.Input) {
    val prefix = "/api/native-workspace/joint-release/v1"
    fun encoded(bytes: ByteArray) = Base64.getEncoder().encodeToString(bytes)
    fun sha(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes)
        .joinToString("") { "%02x".format(it.toInt() and 255) }
    val base = "$prefix/${sha(input.joint)}"
    var assetRequests = 0
    var failure = false
    val transport = object : BotJointReleaseAcquisition.Transport {
        override fun get(origin: String, path: String, token: String, type: String, limit: Int, remainingMs: Long): ByteArray {
            check(origin == input.binding().origin && token == "synthetic-token" && remainingMs > 0)
            if (failure) error("synthetic upstream failure")
            return when {
                path == prefix -> ("{\"v\":1,\"jointEnvelopeBase64\":\"${encoded(input.joint)}\",\"packageEnvelopeBase64\":\"${encoded(input.envelope)}\",\"profileDocumentBase64\":\"${encoded(input.profile)}\"}").toByteArray()
                path == "$base/candidate.json" -> input.manifest.copyOf()
                path.startsWith("$base/sources/") -> checkNotNull(input.sources[path.substringAfterLast('/')]).copyOf()
                path == "$base/bootstrap-iife.js" -> checkNotNull(input.bootstrap).copyOf()
                path.startsWith("$base/assets/") -> { assetRequests++; input.readAsset(path.removePrefix("$base/assets/")) }
                else -> error("unexpected fixture route")
            }
        }
    }
    val config = BotJointReleaseAcquisition.Config(
        { BotJointReleaseAcquisition.Authority(input.binding(), "synthetic-token") },
        input.clock, input.floor, input.keys, input.bundle, input.mode, transport,
    )
    val authorityText = config.authority().toString()
    assertFalse(authorityText.contains("synthetic-token"))
    assertFalse(authorityText.contains(input.binding().sessionId))
    assertFalse(authorityText.contains(input.binding().environmentId))
    val result = BotJointReleaseAcquisition.acquire(config)
    assertNotNull(result)
    assertTrue(assetRequests > 0)
    assertFalse(result!!.productEnabled)
    assertTrue(result.operations.isEmpty())
    assertNull(BotJointReleaseAcquisition.acquire(config.copy(keys = emptyMap())))
    failure = true
    assertNull(BotJointReleaseAcquisition.acquire(config))
    val response = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 3\r\n\r\nabc"
    assertTrue(BotJointReleaseAcquisition.Https.readResponse(ByteArrayInputStream(response.toByteArray()), "application/octet-stream", 3).contentEquals("abc".toByteArray()))
    assertTrue(runCatching { BotJointReleaseAcquisition.Https.readResponse(ByteArrayInputStream(response.dropLast(1).toByteArray()), "application/octet-stream", 3) }.isFailure)
    assertTrue(runCatching { BotJointReleaseAcquisition.Https.readResponse(ByteArrayInputStream(response.replace("200 OK", "302 Found").toByteArray()), "application/octet-stream", 3) }.isFailure)

    val entered = CountDownLatch(2)
    val release = CountDownLatch(1)
    val starts = AtomicInteger()
    val blocking = object : BotJointReleaseAcquisition.Transport {
        override fun get(origin: String, path: String, token: String, type: String, limit: Int, remainingMs: Long): ByteArray {
            starts.incrementAndGet()
            entered.countDown()
            check(release.await(5, TimeUnit.SECONDS))
            error("finished synthetic call")
        }
    }
    val blockedConfig = config.copy(transport = blocking)
    val workers = List(2) { Thread { BotJointReleaseAcquisition.acquire(blockedConfig) }.apply { start() } }
    try {
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        assertNull(BotJointReleaseAcquisition.acquire(blockedConfig))
        assertTrue(starts.get() == 2)
    } finally {
        release.countDown()
        workers.forEach { it.join(5000) }
    }
    assertTrue(workers.none { it.isAlive })
    assertTrue(runCatching {
        BotJointReleaseAcquisition.Https.resolve("synthetic.invalid", 20) {
            Thread.sleep(5000)
            java.net.InetAddress.getLoopbackAddress()
        }
    }.isFailure)
}
