package com.wangzan101.mika.woowbot

import android.graphics.BitmapFactory
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.barcode.BarcodeScannerOptions
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.common.InputImage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.TimeUnit

/** Synthetic public images only. This verifies ML Kit decoding, not the camera or Google scanner UI. */
@RunWith(AndroidJUnit4::class)
class BotQrBitmapDeviceTest {
    private fun decode(name: String): String {
        val assets = InstrumentationRegistry.getInstrumentation().context.assets
        val bitmap = assets.open("qr/$name.png").use { requireNotNull(BitmapFactory.decodeStream(it)) }
        val scanner = BarcodeScanning.getClient(
            BarcodeScannerOptions.Builder().setBarcodeFormats(Barcode.FORMAT_QR_CODE).build()
        )
        return try {
            val codes = Tasks.await(scanner.process(InputImage.fromBitmap(bitmap, 0)), 30, TimeUnit.SECONDS)
            requireNotNull(codes.singleOrNull()?.rawValue)
        } finally {
            scanner.close()
            bitmap.recycle()
        }
    }

    @Test fun validQrDecodesAndMatchesSelectedOrigin() {
        val value = decode("accepted")
        assertEquals("https://fixture.invalid/pair#code=TESTCODE123", value)
        assertEquals(value, BotPairingQr.validate(value, BotOrigin.parse("https://fixture.invalid")))
    }

    @Test fun foreignQrDecodesButCannotPairToSelectedOrigin() {
        val value = decode("foreign")
        assertEquals("https://foreign.invalid/pair#code=TESTCODE123", value)
        assertTrue(runCatching { BotPairingQr.validate(value, BotOrigin.parse("https://fixture.invalid")) }.isFailure)
    }
}
