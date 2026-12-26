package life.kancy.wingbell

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.viewinterop.AndroidView
import com.google.zxing.*
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.multi.qrcode.QRCodeMultiReader
import com.journeyapps.barcodescanner.*
import com.journeyapps.barcodescanner.Size
import kotlinx.coroutines.*

class PairScanner : ComponentActivity() {
    companion object { const val CODE = "pairing-code" }

    private lateinit var preview: BarcodeView
    private var camera by mutableStateOf(CameraState.Ready)
    private var message by mutableStateOf<String?>(null)
    private var reading by mutableStateOf(false)
    private var active = false
    private var expiry: Job? = null
    private val scope = MainScope()
    private val permission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { allowed ->
        if (!allowed) camera = CameraState.Denied
        else if (hasWindowFocus()) startCamera()
    }
    private val picker = registerForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri == null) reading = false else scope.launch {
            try {
                // Read the entire picture, even when the camera has no permission.
                val codes = withContext(Dispatchers.IO) { readCodes(uri) }
                if (codes.isEmpty()) show(UiText.noQr) else accept(codes)
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                show(UiText.imageError)
            } finally { reading = false }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val bars = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
        enableEdgeToEdge(bars, bars)
        preview = BarcodeView(this).apply {
            decoderFactory = DefaultDecoderFactory(listOf(BarcodeFormat.QR_CODE))
            addStateListener(object : CameraPreview.StateListener {
                override fun previewSized() {}
                override fun previewStarted() {}
                override fun previewStopped() {}
                override fun cameraClosed() {}
                override fun cameraError(error: Exception) { camera = CameraState.Unavailable }
            })
        }
        setContent {
            MaterialTheme(colorScheme = darkColorScheme()) {
                BoxWithConstraints(Modifier.fillMaxSize().background(Color.Black)) {
                    val side = scanFrame(maxWidth, maxHeight)
                    AndroidView(factory = { preview }, modifier = Modifier.fillMaxSize(), update = {
                        val pixels = (side.value * it.resources.displayMetrics.density).toInt()
                        it.framingRectSize = Size(pixels, pixels)
                    })
                    ScannerOverlay(camera, message, reading, ::finish, {
                        message = null
                        reading = true
                        picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                    }) {
                        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                    }
                }
            }
        }
        if (savedInstanceState == null && !hasCameraPermission()) permission.launch(Manifest.permission.CAMERA)
        else if (!hasCameraPermission()) camera = CameraState.Denied
    }

    private fun show(text: String) {
        if (message == text) return
        message = text
        expiry?.cancel()
        expiry = scope.launch { delay(3000); message = null }
    }

    private fun accept(codes: List<String>) {
        if (isFinishing) return
        val valid = codes.filter { pairingInvite(it) != null }.distinct()
        when (valid.size) {
            0 -> show(UiText.badInvite)
            1 -> {
                setResult(RESULT_OK, Intent().putExtra(CODE, valid.single()))
                finish()
            }
            else -> show(UiText.multipleInvites)
        }
    }

    private fun readCodes(uri: Uri): List<String> {
        val image = readImage(uri)
        val pixels = IntArray(image.width * image.height)
        image.getPixels(pixels, 0, image.width, 0, 0, image.width, image.height)
        val source = BinaryBitmap(HybridBinarizer(RGBLuminanceSource(image.width, image.height, pixels)))
        return try {
            QRCodeMultiReader().decodeMultiple(source, mapOf(DecodeHintType.TRY_HARDER to true)).map { it.text }
        } catch (_: NotFoundException) { emptyList() }
    }

    private fun hasCameraPermission() =
        checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    override fun onResume() {
        super.onResume()
        if (hasCameraPermission()) startCamera()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && hasCameraPermission() && !isFinishing) startCamera()
    }

    private fun startCamera() {
        if (active) return
        active = true
        camera = CameraState.Ready
        preview.resume()
        preview.decodeContinuous { result -> if (active && !reading) accept(listOf(result.text)) }
    }

    override fun onPause() {
        active = false
        preview.pause()
        super.onPause()
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }
}
