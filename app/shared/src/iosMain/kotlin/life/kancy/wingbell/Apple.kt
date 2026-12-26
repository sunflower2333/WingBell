package life.kancy.wingbell

import androidx.compose.ui.window.ComposeUIViewController
import androidx.compose.runtime.*
import kotlinx.coroutines.*
import platform.Foundation.NSOperationQueue
import platform.UIKit.UIViewController
import platform.UserNotifications.*
import kotlin.io.encoding.Base64

fun interface MediaSelection {
    fun finish(value: String?)
}

/** Use small Foundation-compatible values across the Swift boundary. */
interface AppleHost {
    fun systemLanguage(): String
    fun requestNotifications()
    fun readAccount(): String?
    fun writeAccount(value: String): Boolean
    fun readCache(id: String): String?
    fun historyPath(id: String): String?
    fun removeCache(id: String)
    fun getSetting(key: String): String?
    fun setSetting(key: String, value: String)
    fun openLink(url: String): Boolean
    fun showSettings(): Boolean
    fun choose(mode: String, result: MediaSelection)
    fun qrCode(text: String): String?
    fun appVersion(): String
    fun pushToken(): String?
}

private class AppleDevice(private val host: AppleHost) : Device {
    override val platform = "ios"
    override fun onUiReady() = host.requestNotifications()
    override val glass = true
    override val version get() = host.appVersion()
    private var allowed by mutableStateOf(false)
    override fun notificationsAllowed() = allowed
    fun refreshPermission() {
        UNUserNotificationCenter.currentNotificationCenter().getNotificationSettingsWithCompletionHandler { settings ->
            val status = settings?.authorizationStatus
            NSOperationQueue.mainQueue.addOperationWithBlock {
                allowed = status == UNAuthorizationStatusAuthorized || status == UNAuthorizationStatusProvisional
            }
        }
    }
    override fun loadAccount() = host.readAccount()
    override fun saveAccount(value: String) { check(host.writeAccount(value)) }
    override fun loadMail(id: String) = host.readCache(id)
    override fun historyPath(id: String) = checkNotNull(host.historyPath(id))
    override fun removeLegacyMail(id: String) = host.removeCache(id)
    override fun preference(key: String) = host.getSetting(key)
    override fun setPreference(key: String, value: String) = host.setSetting(key,value)
    override fun open(url: String) = host.openLink(url)
    override fun settings(kind: String) = host.showSettings()
    override fun scan(result: (String?) -> Unit) = host.choose("camera", MediaSelection(result))
    override fun pickAvatar(result: (String?) -> Unit) = host.choose("avatar", MediaSelection(result))
    override fun qr(text: String) = host.qrCode(text)?.let { Base64.decode(it) }
    override fun tokens() = host.pushToken()?.let { mapOf("fcm" to it) }.orEmpty()
}

fun validInvite(text: String) = pairingInvite(text) != null

class AppleInbox(private val host: AppleHost) {
    private val device = AppleDevice(host)
    private val box = Mailbox(device)
    private val scope = CoroutineScope(Dispatchers.Main + SupervisorJob())
    init {
        AppLanguage.restore(device, host.systemLanguage())
        scope.launch { box.restore() }
    }
    fun controller(): UIViewController = ComposeUIViewController { WingBell(box) }
    fun resume() {
        AppLanguage.restore(device, host.systemLanguage())
        device.refreshPermission()
        box.resume()
        scope.launch {
            try { if (box.current.linked) box.configure(box.current.mail.private) }
            catch (e: Exception) { if (e is CancellationException) throw e }
        }
    }
    fun pause() {
        box.background()
        box.stop()
    }
}
