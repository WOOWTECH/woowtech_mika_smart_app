package com.wangzan101.mika.woowbot

import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.system.Os
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.TimeUnit

/** Real provider/proxy FD + real elapsed time. Same-UID boundary test; cross-UID grant evidence
 * belongs to BotWebShareHostDeviceTest and the separate Java test-APK receiver.
 */
@RunWith(AndroidJUnit4::class)
class BotWebShareProviderDeviceTest {
    @Test fun expiredOpenDescriptorsRejectReadsAndReleaseQuotaBeforeReceiverCloses() {
        val ctx=InstrumentationRegistry.getInstrumentation().targetContext
        assertEquals("io.woowtech.agent.pocomediaqa",ctx.packageName)
        val store=BotWebShareFiles.store(ctx)
        val bytes="name,value\r\n台灣,42\r\n".toByteArray()
        val leases=mutableListOf<String>()
        val held=mutableListOf<ParcelFileDescriptor>()
        fun publish(): String {
            val id=store.begin(BotWebSharePolicy.Payload(files=listOf(BotWebSharePolicy.File("expiry.csv","text/csv",bytes.size))))
            leases.add(id)
            store.append(id,0,0,bytes); store.seal(id); store.publish(id)
            return id
        }
        fun denied(reason:String, operation:()->Unit) {
            var failure: Exception?=null
            try { operation() } catch(e: Exception) { failure=e }
            assertNotNull(reason,failure)
        }
        try {
            val id=publish(); val uri=BotWebShareFiles.uri(ctx,id,0)
            val deadline=SystemClock.elapsedRealtime()+BotWebSharePolicy.LEASE_MS+1500
            for(mode in listOf("w","rw","rwt","wa")) {
                denied("provider must deny $mode") { ctx.contentResolver.openFileDescriptor(uri,mode)!!.close() }
            }
            // None of these FDs is read before expiry: no recipient/kernel cached bytes to confuse the assertion.
            repeat(16) { held.add(requireNotNull(ctx.contentResolver.openFileDescriptor(uri,"r"))) }
            denied("active reader quota") { ctx.contentResolver.openFileDescriptor(uri,"r")!!.close() }
            while(SystemClock.elapsedRealtime()<deadline) SystemClock.sleep(minOf(500,deadline-SystemClock.elapsedRealtime()).coerceAtLeast(1))
            denied("old proxy FD new read after expiry") { Os.pread(held[0].fileDescriptor,ByteArray(16),0,16,0) }
            denied("expired new open") { ctx.contentResolver.openFileDescriptor(uri,"r")!!.close() }
            denied("expired metadata") { store.metadata(id,0) }
            assertEquals("retired FDs release permits while still open",0,BotWebShareFiles.readers.count())
            assertEquals(0L,store.reservedBytes())
            assertFalse(ctx.cacheDir.resolve("web-share-leases/$id").exists())
            val fresh=publish(); val next=BotWebShareFiles.uri(ctx,fresh,0)
            val freshFd=requireNotNull(ctx.contentResolver.openFileDescriptor(next,"r"))
            try {
                held.forEach { it.close() }; held.clear()
                // Drain onRelease callbacks; old releases must not decrement the new permit.
                val idle=java.util.concurrent.CountDownLatch(1)
                BotWebShareFiles.readerHandler.post { idle.countDown() }
                assertTrue(idle.await(10,TimeUnit.SECONDS))
                assertEquals(1,BotWebShareFiles.readers.count())
                val actual=ByteArray(bytes.size)
                assertEquals(bytes.size,Os.pread(freshFd.fileDescriptor,actual,0,actual.size,0))
                assertArrayEquals(bytes,actual)
            } finally { freshFd.close() }
        } finally {
            held.forEach { runCatching { it.close() } }
            leases.forEach { runCatching { store.discard(it) } }
        }
    }
}
