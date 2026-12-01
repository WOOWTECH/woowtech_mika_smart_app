package com.wangzan101.mika.woowbot

import android.content.Context
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Test

class ReviewProcessTest {
    @Test fun killedProcessLeavesExpiringReservationWithoutCredential() {
        val dir = Files.createTempDirectory("review-reservation-crash-").toFile()
        try {
            val java = File(System.getProperty("java.home"), "bin/java").path
            val child = ProcessBuilder(java, "-Djava.io.tmpdir=" + System.getProperty("java.io.tmpdir"),
                "-cp", System.getProperty("java.class.path"), "com.wangzan101.mika.woowbot.ReviewStoreProcess",
                dir.path, "crash").redirectErrorStream(true).start()
            assertTrue(child.waitFor(15, TimeUnit.SECONDS))
            assertEquals(0, child.exitValue())
            assertEquals(1, dir.listFiles()!!.count { it.name.startsWith("woowbot-native-reservation-") })
            assertNotNull(dir.listFiles()!!.single { it.name.startsWith("woowbot-native-reservation-") }.readText().toLongOrNull())
            val store = BotNativeStore(Context(dir), nowMillis = { 46_000 })
            var calls = 0
            store.redeemAndAdd("https://fixture.example") { calls++; BotPairingSession("fixture", "{}") }
            assertEquals(1, calls)
            assertEquals(0, dir.listFiles()!!.count { it.name.startsWith("woowbot-native-reservation-") })
        } finally { dir.deleteRecursively() }
    }

    @Test fun cooperatingProcessesSerializeReadModifyWrite() {
        val dir = Files.createTempDirectory("review-process-lock-").toFile()
        val java = File(System.getProperty("java.home"), "bin/java").path
        fun start(name: String): Process = ProcessBuilder(java, "-Djava.io.tmpdir=" + System.getProperty("java.io.tmpdir"),
            "-cp", System.getProperty("java.class.path"), "com.wangzan101.mika.woowbot.ReviewStoreProcess", dir.path, name)
            .redirectErrorStream(true).start()
        fun waitForFile(file: File) {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
            while (!file.exists() && System.nanoTime() < deadline) Thread.sleep(10)
            assertTrue("missing fixture marker ${file.name}", file.exists())
        }
        var first: Process? = null
        var second: Process? = null
        try {
            first = start("first")
            waitForFile(dir.resolve("first-writing"))
            second = start("second")
            waitForFile(dir.resolve("second-started"))
            waitForFile(dir.resolve("second-timedout"))
            assertFalse("second entered write while first owned lock", dir.resolve("second-writing").exists())
            dir.resolve("release-first").writeText("ok")
            assertTrue(first.waitFor(15, TimeUnit.SECONDS))
            assertTrue(second.waitFor(15, TimeUnit.SECONDS))
            assertEquals(first.inputStream.bufferedReader().readText(), 0, first.exitValue())
            assertEquals(second.inputStream.bufferedReader().readText(), 0, second.exitValue())
            assertEquals(setOf("first"), BotNativeStore(Context(dir)).all().map { it.token }.toSet())
            val retry = start("second")
            assertTrue(retry.waitFor(15, TimeUnit.SECONDS))
            assertEquals(retry.inputStream.bufferedReader().readText(), 0, retry.exitValue())
            assertEquals(setOf("first", "second"), BotNativeStore(Context(dir)).all().map { it.token }.toSet())
        } finally {
            first?.destroyForcibly(); second?.destroyForcibly(); dir.deleteRecursively()
        }
    }

}

object ReviewStoreProcess {
    @JvmStatic fun main(args: Array<String>) {
        val dir = File(args[0]); val name = args[1]
        if (name == "crash") {
            BotNativeStore(Context(dir), nowMillis = { 1000 }).redeemAndAdd("https://fixture.example") {
                Runtime.getRuntime().halt(0)
                error("unreachable")
            }
            error("unreachable")
        }
        dir.resolve("$name-started").writeText("ok")
        val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun open(file: File): FileOutputStream {
                dir.resolve("$name-writing").writeText("ok")
                if (name == "first") {
                    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
                    while (!dir.resolve("release-first").exists() && System.nanoTime() < deadline) Thread.sleep(10)
                    check(dir.resolve("release-first").exists())
                }
                return BotNativeStoreSystemFileIo.open(file)
            }
        }
        try { BotNativeStore(Context(dir), io).add("https://fixture.example", BotPairingSession(name, "{}")) }
        catch (e: IOException) {
            if (name != "second" || e.message != "native store busy") throw e
            dir.resolve("second-timedout").writeText("ok")
        }
    }
}
