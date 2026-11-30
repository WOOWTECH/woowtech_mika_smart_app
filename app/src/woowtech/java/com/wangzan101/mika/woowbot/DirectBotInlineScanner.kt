package com.wangzan101.mika.woowbot

import android.app.Activity
import android.view.View
import androidx.annotation.Keep
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.ExperimentalGetImage
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import com.google.mlkit.vision.barcode.BarcodeScannerOptions
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.common.InputImage
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

@Keep
class DirectBotInlineScanner(
    private val activity: Activity,
    private val onCode: (String) -> Unit,
    private val onError: () -> Unit,
) : BotInlineScanner {
    private val previewView = PreviewView(activity)
    override val view: View get() = previewView
    private val closed = AtomicBoolean(false)
    private val delivered = AtomicBoolean(false)
    private val executor = Executors.newSingleThreadExecutor()
    private val scanner = BarcodeScanning.getClient(BarcodeScannerOptions.Builder().setBarcodeFormats(Barcode.FORMAT_QR_CODE).build())
    private var provider: ProcessCameraProvider? = null
    private var preview: Preview? = null
    private var analysis: ImageAnalysis? = null
    private var camera: Camera? = null

    init {
        val future = ProcessCameraProvider.getInstance(activity)
        future.addListener({
            if (!closed.get()) runCatching {
                val p = future.get()
                val v = Preview.Builder().build().also { it.setSurfaceProvider(previewView.surfaceProvider) }
                val a = ImageAnalysis.Builder().setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST).build()
                a.setAnalyzer(executor, ::analyze)
                provider = p
                preview = v
                analysis = a
                camera = p.bindToLifecycle(activity as LifecycleOwner, CameraSelector.DEFAULT_BACK_CAMERA, v, a)
            }.onFailure { if (!closed.get()) onError() }
        }, ContextCompat.getMainExecutor(activity))
    }

    @OptIn(ExperimentalGetImage::class)
    private fun analyze(frame: androidx.camera.core.ImageProxy) {
        val image = frame.image
        if (closed.get() || delivered.get() || image == null) { frame.close(); return }
        runCatching {
            scanner.process(InputImage.fromMediaImage(image, frame.imageInfo.rotationDegrees))
                .addOnSuccessListener { codes ->
                    val raw = codes.firstNotNullOfOrNull { it.rawValue }
                    if (raw != null && !closed.get() && delivered.compareAndSet(false, true)) onCode(raw)
                }
                .addOnCompleteListener { frame.close() }
        }.onFailure { frame.close() }
    }

    override fun setTorch(enabled: Boolean) { camera?.cameraControl?.enableTorch(enabled) }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        analysis?.clearAnalyzer()
        val p = provider
        if (p != null) listOfNotNull(preview, analysis).let { p.unbind(*it.toTypedArray()) }
        scanner.close()
        executor.shutdown()
    }
}
