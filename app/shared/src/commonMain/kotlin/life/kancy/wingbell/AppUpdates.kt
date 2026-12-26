package life.kancy.wingbell

import androidx.compose.runtime.*
import io.ktor.client.*
import io.ktor.client.plugins.*
import io.ktor.client.request.*
import io.ktor.http.*
import kotlinx.coroutines.CancellationException

internal const val PROJECT = "https://github.com/sunflower2333/WingBell"
private val stable = Regex("""(0|[1-9]\d{0,7})\.(0|[1-9]\d{0,7})\.(0|[1-9]\d{0,7})""")

internal fun releaseTag(location: String): String? {
    val prefix = "$PROJECT/releases/tag/v"
    return if (location.startsWith(prefix)) location.removePrefix(prefix).takeIf(stable::matches) else null
}

internal fun newerVersion(installed: String, candidate: String): Boolean {
    val local = installed.substringBefore('-')
    if (!stable.matches(candidate) || !stable.matches(local)) return false
    val a = local.split('.').map(String::toInt)
    val b = candidate.split('.').map(String::toInt)
    val first = a.indices.firstOrNull { a[it] != b[it] } ?: return false
    return b[first] > a[first]
}

internal class AppUpdates(private val device: Device) {
    var checking by mutableStateOf(false)
        private set
    var failed by mutableStateOf(device.preference("release.error") == "1")
        private set
    var available by mutableStateOf(device.preference("release.latest").orEmpty()
        .takeIf { newerVersion(device.version, it) })
        private set

    var checked by mutableStateOf(device.preference("release.latest") != null)
        private set

    suspend fun check(manual: Boolean = false) {
        val today = dayOf(epoch()).toString()
        if (checking || (!manual && device.preference("release.day") == today)) return
        checking = true
        try {
            device.setPreference("release.day", today)
            val client = HttpClient {
                followRedirects = false
                install(HttpTimeout) { requestTimeoutMillis = 10000 }
            }
            try {
                val response = client.head("$PROJECT/releases/latest")
                check(response.status.value in 300..399)
                val tag = requireNotNull(releaseTag(response.headers[HttpHeaders.Location].orEmpty()))
                device.setPreference("release.latest", tag)
                available = tag.takeIf { newerVersion(device.version, it) }
                failed = false
                checked = true
            } finally {
                client.close()
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        } finally {
            checking = false
            device.setPreference("release.error", if (failed) "1" else "0")
        }
    }

    fun openRelease(): Boolean {
        val tag = available ?: return true
        val arch = device.apkArch
        val url = if (arch in setOf("arm64", "x86-64", "generic"))
            "$PROJECT/releases/download/v$tag/wingbell_$arch.apk"
        else "$PROJECT/releases/tag/v$tag"
        return device.open(url)
    }
}
