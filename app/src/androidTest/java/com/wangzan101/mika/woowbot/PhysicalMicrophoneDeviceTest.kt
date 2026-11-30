package com.wangzan101.mika.woowbot

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.ComponentActivity
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.voice.PcmRecorder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Explicit physical-device test: records briefly, checks samples, and retains no audio. */
@RunWith(AndroidJUnit4::class)
class PhysicalMicrophoneDeviceTest {
    @Test fun microphoneRecordsAndCancelDiscardsAudio() {
        val i = InstrumentationRegistry.getInstrumentation()
        assumeTrue("Physical microphone capture requires an explicit opt-in",
            InstrumentationRegistry.getArguments().getString("physicalMicrophone") == "true")
        assertEquals(PackageManager.PERMISSION_GRANTED, i.targetContext.checkSelfPermission(Manifest.permission.RECORD_AUDIO))
        val command = "am start -W -n ${i.targetContext.packageName}/androidx.activity.ComponentActivity"
        android.os.ParcelFileDescriptor.AutoCloseInputStream(i.uiAutomation.executeShellCommand(command)).use { it.readBytes() }
        ActivityScenario.launch(ComponentActivity::class.java).use { scenario ->
            scenario.onActivity { activity ->
                activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON or
                    android.view.WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
            }
            // ActivityScenario may report RESUMED before Android's audio policy promotes the UID to foreground.
            // Starting sooner produces intentionally silenced samples on some phones.
            Thread.sleep(3_000)
            val recorder = PcmRecorder(maxMs = 3_000)
            try {
                assertTrue("Microphone could not start", recorder.start())
                Thread.sleep(1_500)
                val samples = recorder.stop()
                assertTrue("No microphone samples", samples.size >= 8_000)
                assertTrue("Microphone samples are all silent", samples.any { it != 0.toShort() })
                assertTrue("Microphone could not restart", recorder.start())
                Thread.sleep(500)
                recorder.cancel()
                assertTrue("Cancel must discard the recording", recorder.stop().isEmpty())
            } finally { recorder.cancel() }
        }
    }
}
