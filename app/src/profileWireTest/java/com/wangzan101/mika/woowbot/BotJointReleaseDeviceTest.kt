package com.wangzan101.mika.woowbot

import android.os.Build
import android.os.Bundle
import android.os.Process
import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.runners.Parameterized

private object JointDeviceFixture {
    val data: BotJointReleaseFixture by lazy {
        val assets = InstrumentationRegistry.getInstrumentation().context.assets
        BotJointReleaseFixture(assets.open("woowbot/joint-release/joint-vectors.json").use { it.readBytes() })
    }
}

/** One JUnit result per immutable cross-platform case. Only synthetic inputs and test trust are used. */
@RunWith(Parameterized::class)
class BotJointReleaseDeviceTest(private val index: Int, private val caseName: String) {
    companion object {
        @JvmStatic @Parameterized.Parameters(name = "{index}: {1}")
        fun parameters(): List<Array<Any>> = JointDeviceFixture.data.cases.mapIndexed { index, c -> arrayOf(index, c["name"] as String) }
    }
    @Test fun exactBytesAndExpectedResult() {
        val runId = requireNotNull(InstrumentationRegistry.getArguments().getString("jointRunId"))
        require(Regex("[A-Za-z0-9_-]{16,64}").matches(runId))
        val testId = "vector-" + (index + 1).toString().padStart(2, '0')
        InstrumentationRegistry.getInstrumentation().sendStatus(2, Bundle().apply {
            putString("jointRun", runId); putString("jointTest", testId); putString("jointPid", Process.myPid().toString())
        })
        if (index == 0) {
            lifecycleAndSnapshots()
            jointTlsDeviceChecks(InstrumentationRegistry.getInstrumentation().context)
            Log.i("JointRelease", "JT1 run=$runId test=$testId event=tls api=${Build.VERSION.SDK_INT} trusted=pass hostname=refused issuer=refused classic=pass source=pass tamper=refused status401=refused")
        }
        val expected = JointDeviceFixture.data.cases[index]["expected"] as String
        val result = BotJointReleaseVerifier.verify(JointDeviceFixture.data.input(index))
        val actual = if (result == null) "JOINT_RELEASE_UNVERIFIED" else "verified-no-capabilities"
        if (result != null) {
            assertFalse(result.fullWorkspace); assertTrue(result.operations.isEmpty()); assertFalse(result.productEnabled)
            assertFalse(result.runtimeAttestation); assertFalse(result.reusableSessionAuthorization)
        }
        Log.i("JointRelease", "JR1 run=$runId test=$testId event=vector api=${Build.VERSION.SDK_INT} index=${index + 1} expected=$expected actual=$actual")
        assertEquals("vector ${index + 1} $caseName", expected, actual)
    }
}

private fun lifecycleAndSnapshots() {
        val original = JointDeviceFixture.data.input(0)
        jointAcquisitionDeviceChecks(JointDeviceFixture.data.input(0))
        assertNotNull(BotJointReleaseVerifier.verify(original))
        val initialBinding = original.binding()
        var changed = false
        val read = original.readAsset
        val changedRevision = original.copy(binding = { if (changed) initialBinding.copy(revision = initialBinding.revision + 1) else initialBinding },
            readAsset = { name -> changed = true; read(name) })
        assertNull(BotJointReleaseVerifier.verify(changedRevision))
        changed = false
        assertNull(BotJointReleaseVerifier.verify(original.copy(floor = { if (changed) 11 else 1 }, readAsset = { name -> changed = true; read(name) })))
        changed = false
        assertNull(BotJointReleaseVerifier.verify(original.copy(clock = { if (changed) original.clock() - 1 else original.clock() }, readAsset = { name -> changed = true; read(name) })))
        val snapshotInput = JointDeviceFixture.data.input(0)
        val snapshotRead = snapshotInput.readAsset
        val alteredAfterCopy = snapshotInput.copy(readAsset = { name ->
            snapshotInput.manifest.fill(0); snapshotInput.profile.fill(0); snapshotInput.sources.values.forEach { it.fill(0) }
            snapshotInput.bootstrap?.fill(0); snapshotRead(name)
        })
        val proof = requireNotNull(BotJointReleaseVerifier.verify(alteredAfterCopy))
        val jointBefore = proof.jointEnvelope()
        proof.jointEnvelope().fill(0); proof.manifest().fill(0); proof.source("bootstrap.mjs")!!.fill(0)
        proof.asset("web/index.html")!!.fill(0); proof.bootstrap()!!.fill(0)
        assertTrue(proof.jointEnvelope().contentEquals(jointBefore))
        assertTrue(proof.manifest().any { it != 0.toByte() })
        assertTrue(proof.source("bootstrap.mjs")!!.any { it != 0.toByte() })
        assertTrue(proof.asset("web/index.html")!!.any { it != 0.toByte() })
        assertTrue(proof.bootstrap()!!.any { it != 0.toByte() })
    }
