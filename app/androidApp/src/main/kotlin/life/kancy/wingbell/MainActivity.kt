package life.kancy.wingbell

import android.app.Application
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.*
import android.net.Uri
import android.os.*
import android.provider.Settings
import android.util.AtomicFile
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.*
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Locale
import kotlinx.coroutines.*
import kotlin.io.encoding.Base64
import kotlin.math.max

private fun Bitmap.png() = ByteArrayOutputStream().use {
    compress(Bitmap.CompressFormat.PNG, 100, it)
    it.toByteArray()
}
/** Decodes a picture, subsampled so that a large photo cannot exhaust memory. */
internal fun Context.readImage(uri: Uri): Bitmap {
    val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, opts) }
    require(opts.outWidth > 0 && opts.outHeight > 0)
    opts.inJustDecodeBounds = false
    opts.inSampleSize = 1
    while (max(opts.outWidth, opts.outHeight) / opts.inSampleSize > 2048) opts.inSampleSize *= 2
    return checkNotNull(contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, opts) })
}
private fun tag(a: Account, m: Row): String {
    val task = m.str("task_id")
    return if (task.isEmpty()) "${a.id}/message/${m.num("id")}"
    else "${a.id}/task/${Uri.encode(m.thread())}/${Uri.encode(task)}"
}

class BellApplication : Application(), Device {
    val inbox by lazy { Mailbox(this) }
    private val notices by lazy { LiveNotifications(this, inbox) }
    private val prefs by lazy { getSharedPreferences("wingbell_settings", MODE_PRIVATE) }
    private val credentials by lazy { SecureStore(this) }
    internal var host: MainActivity? = null
    internal var visible = false
    internal val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val registrations = mutableMapOf<String,String>()
    private var requestedPush = false
    override fun tokens() = registrations.toMap()
    override fun enablePush() {
        if (!inbox.current.linked) return
        if (notificationsAllowed()) {
            requestedPush = true
            registerPush()
        } else host?.requestNotifications()
    }
    /** Follows changes the user made in the system settings. */
    internal fun refreshPush() {
        if (notificationsAllowed()) {
            if (!requestedPush) enablePush()
            return
        }
        requestedPush = false
        if (registrations.isEmpty()) return
        registrations.clear()
        syncTokens()
    }
    private fun syncTokens() {
        if (inbox.current.linked) scope.launch {
            try { inbox.configure(inbox.current.mail.private) }
            catch (e: Exception) { if (e is CancellationException) throw e }
        }
    }
    internal fun onToken(provider:String,token:String?) {
        if(token.isNullOrBlank() || token=="null")return
        scope.launch {
            if (notificationsAllowed() && registrations.put(provider, token) != token) syncTokens()
        }
    }
    override val platform = "android"
    override val apkArch get() = when (Build.SUPPORTED_ABIS.firstOrNull()) {
        "arm64-v8a" -> "arm64"
        "x86_64" -> "x86-64"
        else -> "generic"
    }
    override val glass get() = Build.VERSION.SDK_INT >= 33
    override val version get() = BuildConfig.VERSION_NAME
    override val aboutVersion get() = BuildConfig.ABOUT_VERSION
    override fun onCreate() {
        super.onCreate()
        AppLanguage.restore(this, resources.configuration.locales[0].toLanguageTag())
        InboxRuntime.mailbox = inbox
        InboxRuntime.onExit = { host?.finishAndRemoveTask() }
        scope.launch {
            // Retry queued notification replies even when nothing else changes.
            while (true) { delay(60_000); notices.drain() }
        }
        scope.launch {
            inbox.restore()
            inbox.updates.collect { s ->
                val now = epoch()
                val rows = s.mail.items.filter { it.num("expires") > now }
                val status = if (s.linked) mapOf(
                    "connection" to if (s.online) "connected" else if (s.retrying) "reconnecting" else "disconnected",
                    "read" to rows.count { it.yes("read") },
                    "unread" to rows.count { !it.yes("read") },
                    "pending" to rows.count { it.waiting() }
                ) else null
                if (s.ready) InboxRuntime.setReceiving(this@BellApplication, status)
                if (s.linked) {
                    notices.drain()
                    if (!requestedPush && notificationsAllowed()) enablePush()
                }
                host?.route()
            }
        }
    }
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        val before = AppLanguage.current
        AppLanguage.restore(this, newConfig.locales[0].toLanguageTag())
        if (AppLanguage.current != before) languageChanged()
    }

    override fun languageChanged() {
        notices.refreshChannels()
        InboxRuntime.service?.languageChanged()
    }

    override fun onUiReady() {
        if (Build.VERSION.SDK_INT >= 33 && !notificationsAllowed() && preference("asked") == null) {
            val activity = host ?: return
            setPreference("asked", "1")
            activity.requestNotifications()
        }
    }

    override fun loadAccount() = credentials.read("session")
    override fun saveAccount(value: String) = credentials.write("session", value)
    private fun file(id: String): AtomicFile {
        require(Regex("[a-f0-9]{16}").matches(id))
        return AtomicFile(File(filesDir, "$id.json"))
    }
    override fun loadMail(id: String) = try {
        file(id).readFully().decodeToString()
    } catch (_: java.io.FileNotFoundException) { null }
    override fun saveMail(id: String, data: String) {
        val target = file(id)
        val out = target.startWrite()
        try { out.write(data.encodeToByteArray()); target.finishWrite(out) }
        catch (e: Exception) { target.failWrite(out); throw e }
    }
    override fun preference(key: String): String? {
        prefs.getString(key, null)?.let { return it }
        val legacy = when {
            key == "setup" -> "setupSkipped"
            key == "powerTip" -> "batteryReminderShown"
            key.startsWith("devices-") -> key
            else -> return null
        }
        return runCatching { credentials.read(legacy) }.getOrNull()
    }
    override fun setPreference(key: String, value: String) = prefs.edit().putString(key, value).apply()
    private fun launch(intent: Intent) = runCatching { checkNotNull(host).startActivity(intent) }.isSuccess
    override fun open(url: String): Boolean {
        val uri = Uri.parse(url)
        return uri.scheme in listOf("https", "http") && !uri.host.isNullOrBlank() && launch(Intent(Intent.ACTION_VIEW, uri))
    }
    override fun settings(kind: String): Boolean {
        val info = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
        val intent = when {
            kind == "battery" -> Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
            kind == "live" && Build.VERSION.SDK_INT >= 36 ->
                Intent(Settings.ACTION_APP_NOTIFICATION_PROMOTION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
            kind == "live" && Build.VERSION.SDK_INT >= 26 ->
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
            kind == "replies" && Build.VERSION.SDK_INT >= 26 ->
                Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                    .putExtra(Settings.EXTRA_CHANNEL_ID, "wingbell_alerts")
            kind == "notifications" && Build.VERSION.SDK_INT >= 26 ->
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
            else -> info
        }
        return launch(intent) || launch(info)
    }
    override fun cancel(account: Account, item: Row) = notices.cancel(tag(account, item))
    override fun clear() = notices.clear()
    override fun notificationsAllowed() =
        getSystemService(android.app.NotificationManager::class.java).let { Build.VERSION.SDK_INT < 24 || it.areNotificationsEnabled() }
    override fun notify(account: Account, mail: Mail, incoming: List<Row>) {
        fun kind(m: Row) = m.str("display").ifBlank { "message" }
        // Rows arrive oldest first, so only the latest state of a task is posted.
        val newest = incoming.filter {
            kind(it) in listOf("message", "live", "alert", "question", "done") && !(visible && kind(it) == "message")
        }.associateBy { tag(account, it) }.values
        for (m in newest) runCatching {
            val kind = kind(m)
            val progress = m.num("progress").toInt()
            val state = when (kind) {
                "live" -> UiText.progress(progress)
                "done" -> UiText.taskEnded
                "question" -> UiText.replyRequired
                "alert" -> UiText.newAlert
                else -> UiText.newMessage
            }
            notices.show(mapOf(
                "device" to account.id, "id" to m.num("id"), "tag" to tag(account,m),
                "title" to if (mail.private) UiText.appTitle(state) else m.str("title"),
                "text" to if (mail.private) UiText.openDetails else m.str("body"),
                "display" to kind, "priority" to m.str("priority").ifBlank { "normal" },
                "activeTask" to m.str("task_id").isNotEmpty(), "progress" to progress,
                "choices" to if (mail.private) null else m.choices(), "expires" to m.num("expires")
            ))
        }
    }
    override fun scan(result: (String?) -> Unit) { host?.scan(result) }
    override fun pickAvatar(result: (String?) -> Unit) { host?.pickAvatar(result) }
    override fun qr(text: String): ByteArray {
        val bits = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 640, 640)
        val pixels = IntArray(640*640) { if (bits[it%640,it/640]) Color.BLACK else Color.WHITE }
        return Bitmap.createBitmap(pixels,640,640, Bitmap.Config.ARGB_8888).png()
    }
}

class MainActivity : ComponentActivity() {
    private val app get() = application as BellApplication
    private var callback: ((String?) -> Unit)? = null
    private val scanner = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        finishPick(result.data?.getStringExtra(PairScanner.CODE)?.takeIf { result.resultCode == RESULT_OK })
    }
    private val picker = registerForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri == null) finishPick(null) else app.scope.launch {
            finishPick(withContext(Dispatchers.IO) { runCatching { avatar(uri) }.getOrDefault("") })
        }
    }
    private fun finishPick(result: String?) {
        val cb = callback
        callback = null
        cb?.invoke(result)
    }
    fun scan(result: (String?) -> Unit) {
        callback = result
        scanner.launch(Intent(this, PairScanner::class.java))
    }
    fun pickAvatar(result: (String?) -> Unit) {
        callback = result
        picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
    }
    private fun avatar(uri: Uri): String {
        val image = readImage(uri)
        val side = minOf(image.width, image.height)
        val crop = Bitmap.createBitmap(image, (image.width - side) / 2, (image.height - side) / 2, side, side)
        return Base64.encode(Bitmap.createScaledBitmap(crop, 128, 128, true).png())
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        app.host = this
        setContent {
            val dark = isSystemInDarkTheme()
            val colors = when {
                Build.VERSION.SDK_INT < 31 -> null
                dark -> dynamicDarkColorScheme(this)
                else -> dynamicLightColorScheme(this)
            }
            // Localize Material resources (including the calendar) without restarting the activity.
            val config = LocalConfiguration.current
            val language = AppLanguage.current
            val localized = remember(config, language) {
                createConfigurationContext(Configuration(config).apply {
                    setLocale(Locale.forLanguageTag(language.tag))
                })
            }
            CompositionLocalProvider(
                LocalContext provides localized,
                LocalConfiguration provides localized.resources.configuration
            ) {
                WingBell(app.inbox, colors)
            }
        }
    }
    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); setIntent(intent); route() }
    fun route() {
        val action = intent?.action ?: return
        val id = app.inbox.current.account?.id ?: return
        val prefix = "life.kancy.wingbell.OPEN_QUESTION/$id/"
        if (action.startsWith(prefix)) {
            app.inbox.focus.value = action.removePrefix(prefix).toLongOrNull()
            intent.action = Intent.ACTION_MAIN
        }
    }
    override fun onResume() {
        super.onResume()
        app.host = this
        app.visible = true
        InboxRuntime.setVisible(this, true)
        app.inbox.resume()
        route()
        app.refreshPush()
    }
    fun requestNotifications() {
        if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 88)
    }
    override fun onPause() { app.visible = false; app.inbox.background(); InboxRuntime.setVisible(this,false); super.onPause() }
    override fun onDestroy() { if (app.host === this) app.host = null; super.onDestroy() }
}
