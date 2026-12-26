package life.kancy.wingbell

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.*
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.*
import kotlinx.serialization.json.*

class PairingInvite(val url: String, val code: String)

internal val pairingCode = Regex("[a-f0-9]{32}")

fun pairingInvite(raw: String?): PairingInvite? {
    if (raw == null || raw.length > 4096) return null
    return runCatching {
        val data = Json.parseToJsonElement(raw).jsonObject
        val url = data.getValue("url").jsonPrimitive
        val code = data.getValue("code").jsonPrimitive
        require(url.isString && code.isString && pairingCode.matches(code.content))
        baseUrl(url.content)
        PairingInvite(url.content, code.content)
    }.getOrNull()
}

enum class CameraState { Ready, Denied, Unavailable }

fun scanFrame(width: Dp, height: Dp): Dp = minOf(340.dp, minOf(width, height) * .72f)

/** Everything drawn above the camera preview. */
@Composable
fun ScannerOverlay(
    camera: CameraState, message: String?, reading: Boolean,
    close: () -> Unit, pick: () -> Unit, settings: () -> Unit
) = BoxWithConstraints(Modifier.fillMaxSize()) {
    val side = scanFrame(maxWidth, maxHeight)
    Canvas(Modifier.fillMaxSize()) {
        val length = side.toPx()
        val radius = 18.dp.toPx()
        val frame = Rect(center - Offset(length / 2, length / 2), Size(length, length))
        val window = RoundRect(frame, CornerRadius(radius))
        drawPath(Path().apply {
            fillType = PathFillType.EvenOdd
            addRect(size.toRect())
            addRoundRect(window)
        }, Color.Black.copy(alpha = .54f))
        drawPath(Path().apply { addRoundRect(window) }, Color.White.copy(alpha = .38f), style = Stroke(1.dp.toPx()))
        val arm = 42.dp.toPx()
        val corner = Path().apply {
            moveTo(frame.left, frame.top + arm)
            lineTo(frame.left, frame.top + radius)
            arcTo(Rect(frame.topLeft, Size(radius * 2, radius * 2)), 180f, 90f, false)
            lineTo(frame.left + arm, frame.top)
        }
        repeat(4) { rotate(it * 90f) { drawPath(corner, Color.White, style = Stroke(4.dp.toPx(), cap = StrokeCap.Round)) } }
    }
    if (camera != CameraState.Ready) Column(Modifier.align(Alignment.Center).width(side - 32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Icon(Glyph.NoPhotography, null, Modifier.size(32.dp), tint = Color.White.copy(alpha = .7f))
        Text(if (camera == CameraState.Denied) UiText.cameraHint else UiText.cameraUnavailable,
            Modifier.padding(top = 12.dp), color = Color.White, textAlign = TextAlign.Center)
        if (camera == CameraState.Denied) TextButton(settings) { Text(UiText.openSettings, color = Color.White) }
    }
    if (message != null) Text(
        message,
        Modifier.align(Alignment.TopCenter).offset(y = minOf((maxHeight + side) / 2 + 20.dp, maxHeight - 54.dp))
            .background(Color.Black.copy(alpha = .87f), CircleShape).padding(horizontal = 16.dp, vertical = 9.dp),
        color = Color.White, textAlign = TextAlign.Center
    )
    Box(Modifier.fillMaxSize().safeDrawingPadding().padding(start = 16.dp, top = 12.dp, end = 24.dp, bottom = 28.dp)) {
        FilledIconButton(close, colors = IconButtonDefaults.filledIconButtonColors(Color.Black.copy(alpha = .45f), Color.White)) {
            Icon(Icons.Default.Close, UiText.close)
        }
        FilledTonalIconButton(pick, Modifier.align(Alignment.BottomEnd).size(60.dp), enabled = !reading) {
            if (reading) CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 2.5.dp)
            else Icon(Glyph.PhotoLibraryOutlined, UiText.choosePhoto, Modifier.size(28.dp))
        }
    }
}
