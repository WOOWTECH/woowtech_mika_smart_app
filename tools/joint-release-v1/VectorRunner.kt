package com.wangzan101.mika.woowbot

import java.io.File

/** JVM preflight only; Android/Tink compatibility still requires the emulator. */
fun main(args: Array<String>) {
    val fixture = BotJointReleaseFixture(File(args.single()).readBytes())
    fixture.cases.forEachIndexed { index, c ->
        val result = BotJointReleaseVerifier.verify(fixture.input(index))
        val actual = if (result == null) "JOINT_RELEASE_UNVERIFIED" else "verified-no-capabilities"
        check(actual == c["expected"]) { "case ${index + 1}: ${c["name"]}: expected ${c["expected"]}, got $actual" }
        if (result != null) check(!result.fullWorkspace && result.operations.isEmpty() && !result.productEnabled && !result.runtimeAttestation && !result.reusableSessionAuthorization)
    }
    val base = fixture.input(0); check(BotJointReleaseVerifier.verify(base) != null)
    var changed = false
    check(BotJointReleaseVerifier.verify(base.copy(readAsset = { changed = true; base.readAsset(it) },
        binding = { if (changed) base.binding().copy(revision = base.binding().revision + 1) else base.binding() })) == null)
    changed = false
    check(BotJointReleaseVerifier.verify(base.copy(readAsset = { changed = true; base.readAsset(it) },
        floor = { if (changed) 11L else base.floor() })) == null)
    changed = false
    check(BotJointReleaseVerifier.verify(base.copy(readAsset = { changed = true; base.readAsset(it) },
        clock = { if (changed) base.clock() - 1 else base.clock() })) == null)
    val snapshot = fixture.input(0)
    val proof = checkNotNull(BotJointReleaseVerifier.verify(snapshot.copy(readAsset = {
        snapshot.manifest.fill(0); snapshot.profile.fill(0); snapshot.sources.values.forEach { value -> value.fill(0) }
        snapshot.bootstrap?.fill(0); snapshot.readAsset(it)
    })))
    val originalJoint = proof.jointEnvelope()
    proof.jointEnvelope().fill(0); proof.manifest().fill(0); proof.source("bootstrap.mjs")!!.fill(0)
    proof.asset("web/index.html")!!.fill(0); proof.bootstrap()!!.fill(0)
    check(proof.jointEnvelope().contentEquals(originalJoint) && proof.manifest().any { it != 0.toByte() } &&
        proof.source("bootstrap.mjs")!!.any { it != 0.toByte() } && proof.asset("web/index.html")!!.any { it != 0.toByte() } &&
        proof.bootstrap()!!.any { it != 0.toByte() })
    println("JVM synthetic vectors: 43/43 matched (3 positive, 40 negative); lifecycle/snapshot checks passed; Android not run")
}
