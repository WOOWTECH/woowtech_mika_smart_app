package com.wangzan101.mika.woowbot

import java.io.File
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.Signature
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

@Suppress("UNCHECKED_CAST")
fun main(args: Array<String>) {
    fun obj(v: Any?) = v as Map<String, Any?>
    val fixture = obj(BotProfileJson.parse(File(args.single()).readBytes(), 500000))
    val defaults = obj(fixture["defaults"])
    val session = obj(defaults["session"])
    val decoder = Base64.getDecoder()
    fun decode(v: Any?) = decoder.decode(v as String)
    val input = BotSignedProfileVerifier.Inputs(defaults["origin"] as String,
        BotSignedProfileVerifier.NativeSession(session["origin"] as String, session["environmentId"] as String,
            session["kind"] as String, session["via"] as String, (session["scopes"] as List<*>).map { it as String }),
        mapOf(fixture["keyId"] as String to decode(fixture["publicKeySPKIBase64"])),
        defaults["minimumReleaseCounter"] as Long, defaults["now"] as Long, true,
        defaults["requiredBootstrapMode"] as String, obj(defaults["assetsBase64"]).mapValues { decode(it.value) },
        decode(defaults["bootstrapBase64"]))
    val document = decode(obj((fixture["cases"] as List<*>).first())["documentBase64"])
    val classic = checkNotNull(BotSignedProfileVerifier.verify(document, input))
    val binding = BotProfileBinding("connection", 2, "native-session", "native-client", input.origin, input.session.environmentId)
    class Store : BotProfileCounterStore {
        val monitor = Any()
        var current = binding
        var now: Long? = input.now
        var floor = BotProfileCounterStore.Floor(0, 0)
        var allowPersist = true
        var revoked = false
        var hasClientScope = true
        var sessionExpiresAt: Long? = null
        var onLock: (() -> Unit)? = null
        var onPersist: (() -> Unit)? = null
        var clockReads = 0
        var onClockRead: ((Int) -> Unit)? = null
        private var owner: Thread? = null
        private val state = object : BotProfileCounterStore.Locked {
            override fun currentBinding(trustedTimeMillis: Long): BotProfileBinding? {
                check(Thread.holdsLock(monitor))
                return if (revoked || !hasClientScope || sessionExpiresAt?.let { trustedTimeMillis >= it } == true) null else current
            }
            override fun trustedTimeMillis(): Long? {
                check(Thread.holdsLock(monitor)); val sample = now; onClockRead?.invoke(++clockReads); return sample
            }
            override fun readFloor(connectionId: String, environmentId: String): BotProfileCounterStore.Floor {
                check(Thread.holdsLock(monitor)); check(connectionId == binding.connectionId && environmentId == binding.environmentId); return floor
            }
            override fun persistFloor(connectionId: String, environmentId: String, floor: BotProfileCounterStore.Floor): Boolean {
                check(Thread.holdsLock(monitor)); if (!allowPersist) return false; this@Store.floor = floor
                onPersist?.invoke(); onPersist = null; return true
            }
        }
        override fun <T : Any> withLock(block: (BotProfileCounterStore.Locked) -> T?): T? = synchronized(monitor) {
            if (owner == Thread.currentThread()) return@synchronized null
            check(owner == null); owner = Thread.currentThread()
            try { onLock?.invoke(); onLock = null; block(state) } finally { owner = null }
        }
        fun tryHostMutation(change: () -> Unit): Boolean = synchronized(monitor) {
            if (owner == Thread.currentThread()) return@synchronized false
            check(owner == null); change(); true
        }
    }
    fun commit(store: Store) = BotProfileCommit.verifyAndCommit(binding, document, input, store)
    fun deniedCommit(change: (Store) -> Unit) {
        val s = Store(); s.onLock = { change(s) }; check(commit(s) == null)
    }
    deniedCommit { it.now = classic.expiresAtMs } // expires between verify and locked commit
    deniedCommit { it.now = input.now - 1 }
    deniedCommit { it.now = null }
    deniedCommit { it.current = binding.copy(generation = 3) }
    deniedCommit { it.current = binding.copy(sessionId = "replaced-session") }
    deniedCommit { it.revoked = true }
    deniedCommit { it.hasClientScope = false }
    deniedCommit { it.floor = BotProfileCounterStore.Floor(classic.releaseCounter + 1, input.now) }
    deniedCommit { it.floor = BotProfileCounterStore.Floor(0, input.now + 1) }
    deniedCommit { it.allowPersist = false }
    deniedCommit { s -> s.onPersist = { s.now = classic.expiresAtMs } }
    deniedCommit { s -> s.onPersist = { s.now = null } }
    deniedCommit { s -> s.onPersist = { s.now = input.now - 1 } }
    deniedCommit { s -> s.onPersist = { s.revoked = true } }
    deniedCommit { s -> s.onPersist = { s.hasClientScope = false } }
    deniedCommit { s -> s.sessionExpiresAt = input.now + 1; s.onPersist = { s.now = input.now + 1 } }
    val store = Store()
    val bound = checkNotNull(commit(store))
    check(store.floor == BotProfileCounterStore.Floor(classic.releaseCounter, input.now))
    fun deniedUse(change: () -> Unit) {
        store.current = binding; store.now = input.now; store.floor = BotProfileCounterStore.Floor(classic.releaseCounter, input.now)
        store.allowPersist = true; store.revoked = false; store.hasClientScope = true; store.sessionExpiresAt = null; store.onPersist = null
        store.onLock = change; var used = false
        check(!BotProfileCommit.useIfCurrent(bound, store) { used = true } && !used)
    }
    deniedUse { store.now = classic.expiresAtMs }
    deniedUse { store.now = null }
    deniedUse { store.now = input.now - 1 }
    deniedUse { store.current = binding.copy(generation = 3) }
    deniedUse { store.current = binding.copy(sessionId = "new-session") }
    deniedUse { store.current = binding.copy(clientId = "new-client") }
    deniedUse { store.current = binding.copy(connectionId = "other") }
    deniedUse { store.current = binding.copy(origin = "https://other.invalid") }
    deniedUse { store.current = binding.copy(environmentId = "other") }
    deniedUse { store.revoked = true }
    deniedUse { store.hasClientScope = false }
    deniedUse { store.floor = BotProfileCounterStore.Floor(classic.releaseCounter + 1, input.now) }
    deniedUse { store.allowPersist = false }
    deniedUse { store.onPersist = { store.now = classic.expiresAtMs } }
    deniedUse { store.onPersist = { store.now = null } }
    deniedUse { store.onPersist = { store.now = input.now - 1 } }
    deniedUse { store.onPersist = { store.revoked = true } }
    deniedUse { store.onPersist = { store.hasClientScope = false } }
    deniedUse { store.sessionExpiresAt = input.now + 1; store.onPersist = { store.now = input.now + 1 } }
    store.current = binding; store.now = classic.expiresAtMs - 1; store.allowPersist = true
    store.revoked = false; store.hasClientScope = true; store.sessionExpiresAt = null; store.onPersist = null
    store.floor = BotProfileCounterStore.Floor(classic.releaseCounter, input.now)
    check(BotProfileCommit.useIfCurrent(bound, store) { check(Thread.holdsLock(store.monitor)); check(it.releaseCounter == classic.releaseCounter) })
    check(store.floor.timeMillis == classic.expiresAtMs - 1)
    val entered = CountDownLatch(1); val release = CountDownLatch(1); val changed = CountDownLatch(1)
    var useResult: Boolean? = null
    val using = thread {
        useResult = BotProfileCommit.useIfCurrent(bound, store) {
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
        }
    }
    check(entered.await(5, TimeUnit.SECONDS))
    val switching = thread { synchronized(store.monitor) { store.current = binding.copy(sessionId = "after-use") }; changed.countDown() }
    check(!changed.await(200, TimeUnit.MILLISECONDS))
    release.countDown(); using.join(); switching.join(); check(changed.count == 0L && useResult == true)
    check(!BotProfileCommit.useIfCurrent(bound, store) {})
    // Fault injection: after the checked sample, a pause crosses expiry. The callback can
    // still begin with a now-expired clock: the candidate makes no real-time execution claim.
    val paused = Store(); val pausedProof = checkNotNull(commit(paused)); paused.clockReads = 0
    paused.onClockRead = { if (it == 2) paused.now = classic.expiresAtMs }
    var observedExpiredAtAction = false
    check(BotProfileCommit.useIfCurrent(pausedProof, paused) { observedExpiredAtAction = paused.now == classic.expiresAtMs })
    check(observedExpiredAtAction)

    // A compliant host rejects direct same-thread mutations, independently of ThreadLocal.
    for (mutation in listOf("revoke", "scope", "floor")) {
        val host = Store(); val hostProof = checkNotNull(commit(host))
        fun change() { when (mutation) {
            "revoke" -> host.revoked = true
            "scope" -> host.hasClientScope = false
            else -> host.floor = BotProfileCounterStore.Floor(classic.releaseCounter + 1, input.now)
        } }
        check(BotProfileCommit.useIfCurrent(hostProof, host) { check(!host.tryHostMutation { change() }) })
        check(host.tryHostMutation { change() })
        check(!BotProfileCommit.useIfCurrent(hostProof, host) {})
    }
    // Negative host control: a host that mutates state directly during the callback violates
    // the contract and bypasses ThreadLocal; demonstrate the gap, never treat this as safe.
    val unsafe = Store(); val unsafeProof = checkNotNull(commit(unsafe))
    check(BotProfileCommit.useIfCurrent(unsafeProof, unsafe) {
        unsafe.revoked = true; unsafe.hasClientScope = false
        unsafe.floor = BotProfileCounterStore.Floor(classic.releaseCounter + 1, input.now)
    })
    check(unsafe.revoked && !unsafe.hasClientScope && unsafe.floor.releaseCounter > classic.releaseCounter)
    check(!BotProfileCommit.useIfCurrent(unsafeProof, unsafe) {})
    check(BotSignedProfileVerifier.verify(document, input.copy(bootstrap = ByteArray(65537))) == null)
    check(BotSignedProfileVerifier.verify(document, input.copy(assets = input.assets + ("bootstrap.mjs" to ByteArray(2097153)))) == null)

    // Ephemeral test signer constructs a valid version 1; no release or fixture private key.
    val keyPair = KeyPairGenerator.getInstance("Ed25519").generateKeyPair()
    fun hash(b: ByteArray) = MessageDigest.getInstance("SHA-256").digest(b).joinToString("") { "%02x".format(it.toInt() and 255) }
    val hashes = input.assets.mapValues { hash(it.value) }
    val payload = ("""{"manifestVersion":1,"releaseCounter":5,"expiresAtMs":${input.now + 1000},"routePolicy":"woow.native-workspace.core.v1.2","serverBundleSHA256":"${"0".repeat(64)}","assets":{"bootstrap.mjs":"${hashes["bootstrap.mjs"]}","file-fetch.mjs":"${hashes["file-fetch.mjs"]}","renderer-client.mjs":"${hashes["renderer-client.mjs"]}"},"fullWorkspace":false,"operations":[]}""").toByteArray()
    val signer = Signature.getInstance("Ed25519"); signer.initSign(keyPair.private); signer.update(payload)
    val encoder = Base64.getEncoder()
    val sourceDoc = ("""{"environmentId":"${input.session.environmentId}","signed":{"v":1,"algorithm":"Ed25519","keyId":"ephemeral-source-test","payloadBase64":"${encoder.encodeToString(payload)}","signatureBase64":"${encoder.encodeToString(signer.sign())}"}}""").toByteArray()
    val sourceInput = input.copy(trustedKeys = mapOf("ephemeral-source-test" to keyPair.public.encoded), mode = "source-modules", bootstrap = null)
    val sourceProof = checkNotNull(BotSignedProfileVerifier.verify(sourceDoc, sourceInput))
    check(sourceProof.verifiedBootstrapSource == null)
    check(BotSignedProfileVerifier.verify(sourceDoc, sourceInput.copy(mode = "classic-iife")) == null)
    check(BotSignedProfileVerifier.verify(document, input.copy(mode = "source-modules")) == null)
    val higherPayload = payload.toString(Charsets.UTF_8).replace("\"releaseCounter\":5", "\"releaseCounter\":6").toByteArray()
    val higherSigner = Signature.getInstance("Ed25519"); higherSigner.initSign(keyPair.private); higherSigner.update(higherPayload)
    val higherDoc = ("""{"environmentId":"${input.session.environmentId}","signed":{"v":1,"algorithm":"Ed25519","keyId":"ephemeral-source-test","payloadBase64":"${encoder.encodeToString(higherPayload)}","signatureBase64":"${encoder.encodeToString(higherSigner.sign())}"}}""").toByteArray()
    check(BotSignedProfileVerifier.verify(higherDoc, sourceInput)?.releaseCounter == 6L)
    val reentrantStore = Store(); val older = checkNotNull(commit(reentrantStore))
    var nestedCalled = false
    check(BotProfileCommit.useIfCurrent(older, reentrantStore) {
        // synchronized monitors are reentrant; both nested use and a genuine higher signed
        // counter must be refused before they can mutate the floor under the outer action.
        check(BotProfileCommit.verifyAndCommit(binding, higherDoc, sourceInput, reentrantStore) == null)
        check(!BotProfileCommit.useIfCurrent(older, reentrantStore) { nestedCalled = true })
        check(reentrantStore.floor.releaseCounter == 5L)
    })
    check(!nestedCalled)
    check(!BotProfileCommit.useIfCurrent(older, reentrantStore) { error("synthetic action failure") })
    check(BotProfileCommit.useIfCurrent(older, reentrantStore) {}) // guard released on exception
    checkNotNull(BotProfileCommit.verifyAndCommit(binding, higherDoc, sourceInput, reentrantStore))
    check(reentrantStore.floor.releaseCounter == 6L)
    check(!BotProfileCommit.useIfCurrent(older, reentrantStore) {})
    for ((name, original) in sourceInput.assets) {
        val expected = original.copyOf(); original[0] = (original[0].toInt() xor 1).toByte()
        check(checkNotNull(sourceProof.sourceAsset(name)).contentEquals(expected))
        val leakedCopy = checkNotNull(sourceProof.sourceAsset(name)); leakedCopy[0] = (leakedCopy[0].toInt() xor 1).toByte()
        check(checkNotNull(sourceProof.sourceAsset(name)).contentEquals(expected))
    }
    check(sourceProof.sourceAsset("unknown") == null)
    println("PASS source-v1, snapshots, limits; sample-time expiry; reentrancy and host positive/negative controls; locked races")
}
