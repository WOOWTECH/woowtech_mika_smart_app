package com.wangzan101.mika.woowbot

import android.os.SystemClock
import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import org.junit.Test

/** Explicitly invoked on a debug candidate while an operator performs one coordinated pairing case. */
class PairingAuditDeviceTest {
    @Test fun observeOneWindow() {
        val args = InstrumentationRegistry.getArguments()
        if (args.getString("pairingAudit") != "true") return
        check(BuildConfig.DEBUG) { "Pairing audit requires a debug candidate" }
        val seconds = args.getString("pairingAuditSeconds")?.toLongOrNull()?.coerceIn(5, 300) ?: 120
        PairingExchangeAudit.reset()
        Log.i(TAG, "armed")
        SystemClock.sleep(seconds * 1000)
        val (auth, legacy) = PairingExchangeAudit.counts()
        Log.i(TAG, "complete authPairPosts=$auth legacyPairPosts=$legacy")
    }

    private companion object { const val TAG = "PairingAudit" }
}
