package life.kancy.wingbell

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.*
import androidx.compose.ui.text.font.FontWeight
import io.ktor.client.*
import io.ktor.client.plugins.*
import io.ktor.client.request.*
import io.ktor.client.statement.*
import io.ktor.http.Url
import io.ktor.http.isSuccess
import io.ktor.utils.io.readRemaining
import kotlinx.io.readByteArray
import kotlinx.coroutines.*
import kotlinx.datetime.*
import kotlin.io.encoding.Base64
import kotlin.time.Instant

fun dayOf(stamp: Long) = Instant.fromEpochSeconds(stamp).toLocalDateTime(TimeZone.currentSystemDefault()).date
fun dayLabel(stamp: Long): String {
    val today=dayOf(epoch())
    val day=dayOf(stamp)
    return when(day) {
        today -> UiText.today
        today.minus(1,DateTimeUnit.DAY) -> UiText.yesterday
        else -> if (AppLanguage.current == AppLanguage.English) {
            if (day.year == today.year) day.toString().drop(5) else day.toString()
        } else {
            (if (day.year == today.year) "" else "${day.year}年") + "${day.month.number}月${day.day}日"
        }
    }
}
fun shortTime(stamp: Long, showDay: Boolean = true): String {
    val time=Instant.fromEpochSeconds(stamp).toLocalDateTime(TimeZone.currentSystemDefault())
    val clock=time.time.toString().take(5)
    return if(showDay && time.date != dayOf(epoch())) time.date.toString().drop(5)+" "+clock else clock
}
expect fun decodeImage(bytes: ByteArray): ImageBitmap?

internal val images=mapOf("robot" to "🤖","fox" to "🦊","penguin" to "🐧","cat" to "🐱","owl" to "🦉",
    "panda" to "🐼","whale" to "🐳","rocket" to "🚀","planet" to "🪐","star" to "⭐","leaf" to "🌿","bell" to "🔔",
    "books" to "📚","palette" to "🎨","gear" to "⚙️","satellite" to "🛰️")
private fun initial(name: String) =
    if (name.isEmpty()) "?" else name.take(if (name[0].isHighSurrogate()) 2 else 1).uppercase()
@Composable
fun Avatar(name: String, avatar: String, size: Dp=52.dp) {
    val icon=remember(avatar) {
        if(avatar.startsWith("png:iVBORw0KGgo") && avatar.length < 98304)
            runCatching { decodeImage(Base64.decode(avatar.drop(4))) }.getOrNull() else null
    }
    val preset = if (avatar == "group") UiText.group.first().toString() else images[avatar]
    val primary = palette.primary
    val tint = remember(primary,name,preset) {
        val hi = maxOf(primary.red,primary.green,primary.blue)
        val delta = hi - minOf(primary.red,primary.green,primary.blue)
        val h = when {
            delta == 0f -> 0f
            hi == primary.red -> (primary.green - primary.blue) / delta
            hi == primary.green -> 2f + (primary.blue - primary.red) / delta
            else -> 4f + (primary.red - primary.green) / delta
        }
        val hue = (360f + h*60f + listOf(0,41,-54,95,-19,140,-88,62)[name.hashCode() and 7]) % 360f
        Brush.linearGradient(listOf(
            Color.hsl((hue + 14f) % 360f, .74f, if (preset == null) .64f else .83f),
            Color.hsl(hue, .63f, if (preset == null) .39f else .60f)
        ))
    }
    Box(Modifier.size(size).clip(CircleShape).background(tint),contentAlignment=Alignment.Center) {
        if(icon!=null) Image(icon,name,Modifier.fillMaxSize(),contentScale=ContentScale.Crop)
        else if (avatar == "group") Box(Modifier.fillMaxSize().background(palette.primaryContainer),contentAlignment=Alignment.Center) {
            Icon(Glyph.GroupsRounded, null, Modifier.size(size * .54f), tint=palette.onPrimaryContainer)
        }
        else Text(preset ?: initial(name),fontSize=(size.value*if(preset==null).415f else .56f).sp,
            color=Color.White, fontWeight=FontWeight.SemiBold, maxLines=1)
    }
}

private val embedded = Regex("""!\[([^\]\n]*)]\(cid:image\)""")
private val imageTag = Regex("""!\[([^\]\n]*)]\(([^)\s]+)\)""")
private val linePrefix = Regex("""^(?:>{1,6}|#{1,6}) +""")
private val bullet = Regex("""^[-*+] +""")
private val markup = Regex("""`([^`]+)`|\*\*([^*]+)\*\*""")

internal fun messagePreview(body: String): String =
    body.replace(imageTag) { (UiText.imageLabel + " " + it.groupValues[1]).trimEnd() }.lineSequence()
        .map { it.trim() }.filter { it.isNotEmpty() }
        .joinToString("\n") { line ->
            line.replaceFirst(linePrefix, "").replaceFirst(bullet, "• ")
                .replace(markup) { it.groupValues[1].ifBlank { it.groupValues[2] } }
        }

internal fun webAddress(value: String, image: Boolean = false): Url? {
    if (value.length > 4096 || value.any { it <= ' ' || it == '\\' }) return null
    if (!value.startsWith("https://") && (image || !value.startsWith("http://"))) return null
    val authority = value.substringAfter("://").takeWhile { it !in "/?#" }
    if (authority.isBlank() || '@' in authority) return null
    return runCatching { Url(value) }.getOrNull()?.takeIf {
        it.host.isNotBlank() && it.user == null && it.password == null && it.port in 1..65535
    }
}

private val publicMedia by lazy {
    HttpClient {
        followRedirects = false
        install(HttpTimeout) { requestTimeoutMillis = 15000 }
    }
}

@Composable
internal fun RemoteImage(alt: String, source: String) {
    val url = remember(source) { webAddress(source, image = true) }
    if (url == null) {
        Text(alt.ifBlank { UiText.image } + UiText.httpsOnly)
        return
    }
    var attempt by remember(source) { mutableIntStateOf(0) }
    var loading by remember(source) { mutableStateOf(false) }
    var bitmap by remember(source) { mutableStateOf<ImageBitmap?>(null) }
    LaunchedEffect(source, attempt) {
        if (attempt == 0) return@LaunchedEffect
        loading = true
        try {
            // Separate anonymous requests from the paired API. No cookies or redirects.
            bitmap = withContext(Dispatchers.Default) {
                publicMedia.prepareGet(url).execute { response ->
                    check(response.status.isSuccess())
                    val limit = 5L * 1024 * 1024
                    val bytes = response.bodyAsChannel().readRemaining(limit + 1).readByteArray()
                    require(bytes.size <= limit)
                    decodeImage(bytes)
                }
            }
        } catch (e: Exception) {
            if (e is CancellationException) throw e
        } finally { loading = false }
    }
    when {
        loading -> CircularProgressIndicator(Modifier.size(24.dp))
        bitmap != null -> Image(checkNotNull(bitmap), alt, Modifier.heightIn(max = 360.dp).clip(RoundedCornerShape(12.dp)))
        else -> TextButton({ attempt++ }) {
            val action = if (attempt == 0) UiText.loadImage else UiText.retryImage
            Text(listOf(alt, "$action · ${url.host}").filter { it.isNotEmpty() }.joinToString("\n"))
        }
    }
}

@Composable
internal fun Attachment(encoded: String, alt: String, thumbnail: Boolean) {
    val image by produceState<ImageBitmap?>(null, encoded) {
        if (encoded.length in 1..174764 && (encoded.startsWith("iVBORw0KGgo") || encoded.startsWith("/9j/"))) {
            value = withContext(Dispatchers.Default) {
                runCatching { decodeImage(Base64.decode(encoded).also { require(it.size <= 131072) }) }.getOrNull()
            }
        }
    }
    val bounds = if (thumbnail) Modifier.sizeIn(maxWidth = 320.dp, maxHeight = 190.dp)
        else Modifier.sizeIn(maxWidth = 720.dp, maxHeight = 600.dp)
    image?.let { Image(it, alt.ifBlank { UiText.inlineImage }, bounds.clip(RoundedCornerShape(12.dp))) }
        ?: Text(UiText.missingImage, color = palette.onSurfaceVariant)
}

@Composable
internal fun Snippet(message: Row, inRoom: Boolean) {
    val body = message.str("body")
    val data = message.str("image_base64")
    val limit = when {
        message.str("display") == "question" -> Int.MAX_VALUE
        inRoom && data.isEmpty() -> 5
        else -> 3
    }
    val marker = remember(body, data) { if (data.isEmpty()) null else embedded.find(body) }
    @Composable fun part(text: String) {
        val preview = remember(text, AppLanguage.current) { messagePreview(text) }
        if (preview.isNotBlank()) Text(preview, maxLines = limit, lineHeight = 21.sp,
            style = MaterialTheme.typography.bodyMedium, color = palette.onSurfaceVariant,
            overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
    }
    part(if (marker == null) body else body.substring(0, marker.range.first))
    if (data.isNotEmpty()) Attachment(data, marker?.groupValues?.get(1).orEmpty(), true)
    if (marker != null) part(body.substring(marker.range.last + 1).replace(embedded, ""))
}

fun dateTime(stamp: Long): String {
    val time = Instant.fromEpochSeconds(stamp).toLocalDateTime(TimeZone.currentSystemDefault())
    return "${time.date} ${time.time.toString().take(5)}"
}
