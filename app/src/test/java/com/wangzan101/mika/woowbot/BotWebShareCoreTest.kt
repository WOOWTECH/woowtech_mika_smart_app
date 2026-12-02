package com.wangzan101.mika.woowbot

import org.junit.Assert.*
import org.junit.Test
import java.nio.file.Files
import java.nio.file.Path
import com.wangzan101.mika.woowbot.BotWebSharePolicy.File as ShareFile
import com.wangzan101.mika.woowbot.BotWebSharePolicy.Payload

class BotWebShareCoreTest {
    private fun rejected(action: () -> Unit) { try { action(); fail("must reject") } catch (_: IllegalArgumentException) {} }
    private fun unavailable(action: () -> Unit) { try { action(); fail("must be unavailable") } catch (_: java.io.FileNotFoundException) {} }
    private fun fixture(test: (Path, BotWebShareStore, (Long) -> Unit, MutableList<String>) -> Unit) {
        val root = Files.createTempDirectory("share-store-test")
        var now = 1000L
        val retired = mutableListOf<String>()
        val store = BotWebShareStore(root, { now }, { retired.add(it) })
        try { test(root, store, { now = it }, retired) }
        finally { Files.walk(root).use { it.sorted(Comparator.reverseOrder()).forEach(Files::deleteIfExists) } }
    }
    @Test fun policyAcceptsNamedCsvAndFourConservativeTypes() {
        listOf("text/csv" to "數據.csv", "text/plain" to "note.txt", "image/png" to "photo.png",
            "image/jpeg" to "photo.JPEG", "application/pdf" to "report.pdf").forEach { (type,name) ->
            assertTrue(BotWebSharePolicy.valid(Payload(files = listOf(ShareFile(name,type,17)))))
        }
        assertTrue(BotWebSharePolicy.valid(Payload(title="Title")))
        assertTrue(BotWebSharePolicy.valid(Payload(text="Text\nsecond", url="https://example.invalid/p?q=1")))
    }
    @Test fun policyRejectsUnsafeNamesUrlsBidiAndInvalidUnicode() {
        listOf("../a.csv", "/a.csv", "a\\b.csv", " a.csv", ".a.csv", "a\n.csv", "a\u202e.csv", "a.exe", "csv", "\uD800.csv").forEach {
            assertFalse(it, BotWebSharePolicy.valid(Payload(files=listOf(ShareFile(it,"text/csv",10)))))
        }
        listOf("http://example.invalid", "https://user:pass@example.invalid", "file:///a", "https://example.invalid:0/a", "https://example.invalid/\n").forEach {
            assertFalse(it, BotWebSharePolicy.valid(Payload(url=it)))
        }
        assertFalse(BotWebSharePolicy.valid(Payload(text="\u202e spoof")))
        assertFalse(BotWebSharePolicy.valid(Payload(text="文".repeat(3000))))
    }
    @Test fun metadataBoundsAreExactAndDoNotAcceptUnknownMime() {
        val file = ShareFile("a.csv","text/csv",BotWebSharePolicy.MAX_FILE_BYTES)
        assertTrue(BotWebSharePolicy.valid(Payload(files=listOf(file,file))))
        assertFalse(BotWebSharePolicy.valid(Payload(files=listOf(file,file,file))))
        assertFalse(BotWebSharePolicy.valid(Payload(files=List(5) { file.copy(size=1) })))
        assertFalse(BotWebSharePolicy.valid(Payload(files=listOf(file.copy(size=0)))))
        assertFalse(BotWebSharePolicy.valid(Payload(files=listOf(file.copy(size=file.size+1)))))
        assertFalse(BotWebSharePolicy.valid(Payload(files=listOf(file.copy(type="application/octet-stream")))))
    }
    @Test fun csvAndTextRejectMalformedUtf8AndNul() {
        for (type in listOf("text/plain","text/csv")) {
            assertTrue(BotWebSharePolicy.validContent(type,"name,value\r\n台灣,42\r\n".toByteArray()))
            assertFalse(BotWebSharePolicy.validContent(type,byteArrayOf(0xc0.toByte(),0xaf.toByte())))
            assertFalse(BotWebSharePolicy.validContent(type,byteArrayOf(65,0,66)))
        }
        assertFalse(BotWebSharePolicy.validContent("image/png","not png".toByteArray()))
    }
    @Test fun sessionRejectsIframesWrongOriginWrongViewProxyAndRetiredEpoch() {
        val view = Any(); val proxy = Any(); val session = BotWebShareSession(view,"https://share.invalid")
        session.challenge("a")
        assertFalse(session.bind(view,"https://share.invalid",false,proxy,"a"))
        assertFalse(session.bind(view,"https://other.invalid",true,proxy,"a"))
        assertFalse(session.bind(Any(),"https://share.invalid",true,proxy,"a"))
        assertFalse(session.bind(view,"https://share.invalid",true,proxy,"old"))
        assertTrue(session.bind(view,"https://share.invalid",true,proxy,"a"))
        assertFalse(session.bind(view,"https://share.invalid",true,Any(),"a"))
        assertFalse(session.accepts(view,"https://share.invalid",true,Any(),"a"))
        assertTrue(session.accepts(view,"https://share.invalid",true,proxy,"a"))
        session.invalidate()
        assertFalse(session.accepts(view,"https://share.invalid",true,proxy,"a"))
        session.challenge("b")
        assertFalse(session.bind(view,"https://share.invalid",true,proxy,"a"))
        assertTrue(session.bind(view,"https://share.invalid",true,Any(),"b"))
    }
    @Test fun sequentialChunksProduceExactBytesOnlyAfterSealAndPublish() = fixture { _,store,_,_ ->
        val bytes = "name,value\nrow,123456789\n".repeat(4000).toByteArray()
        val id = store.begin(Payload(files=listOf(ShareFile("rows.csv","text/csv",bytes.size))))
        unavailable { store.metadata(id,0) }
        for (offset in bytes.indices step BotWebSharePolicy.CHUNK_BYTES) {
            store.append(id,0,offset,bytes.copyOfRange(offset,minOf(offset+BotWebSharePolicy.CHUNK_BYTES,bytes.size)))
        }
        store.seal(id)
        unavailable { store.metadata(id,0) }
        store.publish(id)
        assertEquals("rows.csv",store.metadata(id,0).name)
        val result = ByteArray(bytes.size)
        assertEquals(bytes.size,store.read(id,0,0,result.size,result))
        assertArrayEquals(bytes,result)
        assertEquals(0,store.read(id,0,bytes.size.toLong(),1,ByteArray(1)))
    }
    @Test fun chunksRejectReplayOverflowWrongIndexIncompleteAndInvalidContent() = fixture { _,store,_,_ ->
        val id = store.begin(Payload(files=listOf(ShareFile("a.txt","text/plain",4))))
        rejected { store.append(id,1,0,byteArrayOf(65)) }
        rejected { store.append(id,0,0,ByteArray(BotWebSharePolicy.CHUNK_BYTES+1)) }
        store.append(id,0,0,byteArrayOf(65,66))
        rejected { store.append(id,0,0,byteArrayOf(65)) }
        rejected { store.append(id,0,2,byteArrayOf(65,66,67)) }
        rejected { store.seal(id) }
        store.append(id,0,2,byteArrayOf(0,66))
        rejected { store.seal(id) }
        store.discard(id)
        assertEquals(0,store.count())
    }
    @Test fun cancellationDeletesUnpublishedBytesAndReclaimsQuota() = fixture { root,store,_,_ ->
        val id = store.begin(Payload(files=listOf(ShareFile("a.csv","text/csv",5))))
        store.append(id,0,0,"hello".toByteArray())
        assertEquals(5L,store.reservedBytes())
        store.discard(id); store.discard(id)
        assertEquals(0L,store.reservedBytes())
        assertFalse(Files.exists(root.resolve(id)))
        unavailable { store.publish(id) }
    }
    @Test fun quotaIncludesPublishedLeasesAndReleasesOnlyOnDiscardOrExpiry() = fixture { _,store,time,_ ->
        val big = Payload(files=List(2) { ShareFile("a.csv","text/csv",BotWebSharePolicy.MAX_FILE_BYTES) })
        val first = store.begin(big); store.begin(big)
        rejected { store.begin(Payload(files=listOf(ShareFile("a.csv","text/csv",1)))) }
        store.discard(first)
        store.begin(big)
        time(61_000); store.sweep()
        assertEquals(0L,store.reservedBytes())
        repeat(BotWebShareStore.MAX_SESSIONS) { store.begin(Payload(text="text")) }
        rejected { store.begin(Payload(text="text")) }
    }
    @Test fun leaseSurvivesUnrelatedCancellationButReadAndMetadataFailAtExactDeadline() = fixture { root,store,time,retired ->
        val id = store.begin(Payload(files=listOf(ShareFile("a.csv","text/csv",5))))
        store.append(id,0,0,"hello".toByteArray()); store.seal(id); store.publish(id)
        val other = store.begin(Payload(text="cancel")); store.discard(other)
        time(120_999)
        assertEquals(5,store.read(id,0,0,5,ByteArray(5)))
        time(121_000)
        unavailable { store.read(id,0,0,5,ByteArray(5)) }
        unavailable { store.metadata(id,0) }
        assertEquals(0L,store.reservedBytes()); assertFalse(Files.exists(root.resolve(id))); assertTrue(retired.contains(id))
    }
    @Test fun scheduleSweepDeletesWithoutReadAndClockRollbackFailsClosed() = fixture { root,store,time,_ ->
        val id = store.begin(Payload(text="expire"))
        time(61_000); store.sweep(); assertFalse(Files.exists(root.resolve(id)))
        val next = store.begin(Payload(text="clock"))
        time(60_000); unavailable { store.seal(next) }
        assertEquals(0,store.count())
    }
    @Test fun processRestartClearsOldPublishedAndPartialFiles() = fixture { root,store,_,_ ->
        val id = store.begin(Payload(text="lease")); store.seal(id); store.publish(id)
        val partial = store.begin(Payload(files=listOf(ShareFile("a.txt","text/plain",2))))
        store.append(partial,0,0,byteArrayOf(65))
        val restarted = BotWebShareStore(root,{2000})
        assertEquals(0,restarted.count()); unavailable { restarted.metadata(id,0) }
        Files.newDirectoryStream(root).use { assertFalse(it.iterator().hasNext()) }
    }
    @Test fun wireRejectsUnknownFieldsWrongTypesHugeInputAndSnapshotsMetadata() {
        assertNull(BotWebShareWire.objectFrom(" ".repeat(BotWebSharePolicy.MAX_WIRE_CHARS+1)))
        assertNull(BotWebShareWire.objectFrom("[]"))
        fun decode(raw:String) = BotWebShareWire.payload(requireNotNull(BotWebShareWire.objectFrom(raw)))
        assertNull(decode("""{"text":12}""")); assertNull(decode("""{"text":"yes","path":"/tmp"}"""))
        assertNull(decode("""{"files":[{"name":"a.csv","type":"text/csv","size":"2"}]}"""))
        assertEquals("text/csv",decode("""{"files":[{"name":"a.csv","type":"text/csv","size":2}]}""")!!.files[0].type)
    }
    @Test fun cancelStormCannotAdmitAnotherTaskBeforeLateCleanupCompletes() {
        val gate = BotWebShareWorkGate()
        assertTrue(gate.enter())
        // Pending cleared by cancel; gate deliberately belongs to the worker, not Pending.
        repeat(10_000) { assertFalse(gate.enter()) }
        assertTrue(gate.busy()) // worker result arrived but its late lease still needs deleting
        assertFalse(gate.enter())
        gate.release() // only after worker + cleanup completion
        assertTrue(gate.enter()); gate.release()
    }
    @Test fun expiredReadersReturnQuotaExactlyOnceEvenWhenNeverClosed() {
        val readers = BotWebShareReaders()
        val held = List(16) { requireNotNull(readers.acquire("old")) }
        assertNull(readers.acquire("new"))
        readers.retire("old")
        assertEquals(0,readers.count())
        val fresh = requireNotNull(readers.acquire("new"))
        held.forEach { assertFalse(readers.valid(it)); readers.release(it); readers.release(it) }
        assertEquals(1,readers.count()); assertTrue(readers.valid(fresh))
        readers.retire("old"); assertEquals(1,readers.count())
    }
    @Test fun chooserSuccessRequiresSelectionAndCancellationSettlesOnce() {
        val results = mutableListOf<Boolean>()
        val cancel = BotWebShareChoice { results.add(it) }
        assertTrue(results.isEmpty()) // opening the chooser does not settle
        cancel.cancelledOrFailed(); cancel.selected(); cancel.cancelledOrFailed()
        assertEquals(listOf(false),results)
        val selection = BotWebShareChoice { results.add(it) }
        selection.selected(); selection.cancelledOrFailed(); selection.selected()
        assertEquals(listOf(false,true),results)
    }
    @Test fun actualChooserResultIncludesCopyEditAndRedactedCrossProfileButMissingCallbackFails() {
        for (type in listOf(-1,0,1,2)) assertTrue(BotWebShareChoice.completedCallback(type,false))
        assertTrue(BotWebShareChoice.completedCallback(null,true))
        assertFalse(BotWebShareChoice.completedCallback(null,false))
        assertFalse(BotWebShareChoice.completedCallback(99,false))
    }
    @Test fun deletionFailureRetiresCapabilityAndReadersBeforeDiskRetryWithoutReleasingQuota() {
        val root = Files.createTempDirectory("share-delete-failure")
        var deny = false
        val readers = BotWebShareReaders()
        val store = BotWebShareStore(root,{1000},retired={readers.retire(it)},deletePath={
            if (deny) throw java.io.IOException("injected deletion failure")
            Files.deleteIfExists(it); Unit
        })
        try {
            val id = store.begin(Payload(files=listOf(ShareFile("a.csv","text/csv",5))))
            store.append(id,0,0,"hello".toByteArray()); store.seal(id); store.publish(id)
            val permit = requireNotNull(readers.acquire(id))
            deny = true
            try { store.discard(id); fail("deletion must fail") } catch (_: java.io.IOException) {}
            assertFalse(readers.valid(permit)); assertEquals(0,readers.count())
            assertEquals(5L,store.reservedBytes()); assertTrue(Files.exists(root.resolve(id)))
            unavailable { store.metadata(id,0) }; unavailable { store.read(id,0,0,5,ByteArray(5)) }
            unavailable { store.publish(id) }; unavailable { store.append(id,0,0,byteArrayOf(1)) }
            // Provider acquires permits only after successful metadata lookup under store monitor.
            deny = false; store.sweep()
            assertEquals(0L,store.reservedBytes()); assertFalse(Files.exists(root.resolve(id)))
        } finally { Files.walk(root).use { it.sorted(Comparator.reverseOrder()).forEach(Files::deleteIfExists) } }
    }
}
