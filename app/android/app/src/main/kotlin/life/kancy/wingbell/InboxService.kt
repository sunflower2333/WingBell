package life.kancy.wingbell

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor

private const val DELIVERY_ID = 43
private const val DELIVERY_CHANNEL = "wingbell_delivery"
private const val EXIT = "life.kancy.wingbell.EXIT"
private const val ACQUIRE = "life.kancy.wingbell.ACQUIRE_WAKE_LOCK"
private const val RELEASE = "life.kancy.wingbell.RELEASE_WAKE_LOCK"

// A stale notification action must never start a new receiver service.
class InboxActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        InboxRuntime.service?.handleAction(intent.action)
    }
}

// Android 12+ requires the notification to launch an activity directly when
// the action needs to show system UI. Never prompt on service startup.
class WakeLockActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        try {
            val service = InboxRuntime.service ?: return
            if (savedInstanceState != null || !service.acquireWakeLock()) return
            val power = getSystemService(PowerManager::class.java)
            if (power.isIgnoringBatteryOptimizations(packageName)) return

            val app = Uri.fromParts("package", packageName, null)
            val request = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, app)
            runCatching { startActivity(request) }.recoverCatching {
                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
            }.recoverCatching {
                startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, app))
            }.onFailure { Log.w("WingBell", "Battery settings unavailable", it) }
        } finally {
            finish()
        }
    }
}

internal data class InboxStatus(
    val connection: String = "disconnected",
    val read: Int = 0,
    val unread: Int = 0,
    val pending: Int = 0,
)

// One inbox owns the socket, storage cursor and receipts. Closing the activity
// detaches its view without starting a second Dart isolate or copying tokens.
internal object InboxRuntime {
    private var engine: FlutterEngine? = null
    lateinit var notifications: LiveNotifications
        private set
    var status: InboxStatus? = null
        private set
    private var visible = false
    private var exited = false
    var service: InboxService? = null

    fun engine(context: Context): FlutterEngine {
        engine?.let { return it }
        val app = context.applicationContext
        val next = FlutterEngine(app)
        engine = next
        notifications = LiveNotifications(app, next.dartExecutor.binaryMessenger)
        next.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        return next
    }

    fun setVisible(context: Context, value: Boolean) {
        visible = value
        if (value) exited = false
        if (value && status != null) start(context)
    }

    fun exit() {
        exited = true
        status = null
        notifications.exitInbox()
    }

    fun setReceiving(context: Context, values: Map<*, *>?) {
        if (exited) return
        status = values?.let {
            InboxStatus(it["connection"] as String, it["read"] as Int,
                it["unread"] as Int, it["pending"] as Int)
        }
        if (status == null) {
            context.stopService(Intent(context, InboxService::class.java))
        } else if (service != null) {
            service?.refreshNotice()
        } else if (visible) {
            start(context)
        }
    }

    private fun start(context: Context) {
        service?.let {
            it.refreshNotice()
            return
        }
        val intent = Intent(context, InboxService::class.java)
        try {
            if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent)
            else context.startService(intent)
        } catch (e: IllegalStateException) {
            // A user can leave the activity while pairing is finishing.
            Log.w("WingBell", "Foreground start deferred until the next resume", e)
        } catch (e: SecurityException) {
            Log.w("WingBell", "Background delivery unavailable", e)
        }
    }
}

class InboxService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var displayed: InboxStatus? = null
    private var awaitingPermission = false
    private val connectivity by lazy { getSystemService(ConnectivityManager::class.java) }
    private var wakeLock: PowerManager.WakeLock? = null

    private fun action(id: String, label: String, icon: Int): Notification.Action {
        val pending = if (id == ACQUIRE) {
            val intent = Intent(this, WakeLockActivity::class.java).setAction(id)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION)
            PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE)
        } else {
            val intent = Intent(this, InboxActionReceiver::class.java).setAction(id)
            PendingIntent.getBroadcast(this, 0, intent, PendingIntent.FLAG_IMMUTABLE)
        }
        return Notification.Action.Builder(Icon.createWithResource(this, icon), label, pending).build()
    }

    fun acquireWakeLock(): Boolean {
        if (wakeLock?.isHeld == true || InboxRuntime.status == null) return false
        // The user-controlled CPU lock and the system's Doze exemption are independent.
        wakeLock = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "WingBell:Inbox")
            .apply {
                setReferenceCounted(false)
                acquire()
            }
        refreshNotice(actionsChanged = true)
        return true
    }

    private fun releaseWakeLock() {
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
    }

    fun handleAction(action: String?) {
        when (action) {
            EXIT -> {
                releaseWakeLock()
                InboxRuntime.exit()
                stopSelf()
                return
            }
            RELEASE -> releaseWakeLock()
            else -> return
        }
        refreshNotice(actionsChanged = true)
    }

    fun refreshNotice(actionsChanged: Boolean = false) {
        val current = InboxRuntime.status ?: InboxStatus()
        val offline = connectivity.activeNetwork == null
        val status = if (offline) current.copy(connection = "disconnected") else current
        val manager = getSystemService(NotificationManager::class.java)
        val allowed = Build.VERSION.SDK_INT < 24 || manager.areNotificationsEnabled()
        if (!actionsChanged && displayed == status && !(awaitingPermission && allowed)) return
        val label = when (status.connection) {
            "connected" -> "已连接"
            "reconnecting" -> "正在重连"
            else -> "未连接"
        }
        val wakeAction = if (wakeLock?.isHeld == true)
            action(RELEASE, "release wake lock", android.R.drawable.ic_lock_idle_lock)
        else action(ACQUIRE, "acquire wake lock", android.R.drawable.ic_lock_idle_lock)
        val notice = noticeBuilder().setContentTitle("羽铃 · $label")
            .setContentText("已读 ${status.read} · 未读 ${status.unread} · 待回复 ${status.pending}")
            .addAction(action(EXIT, "exit", android.R.drawable.ic_menu_close_clear_cancel))
            .addAction(wakeAction)
            .build()
        // Pairing may start the service before the notification permission prompt.
        if (displayed == null || (awaitingPermission && allowed)) {
            startForeground(DELIVERY_ID, notice)
        } else if (allowed) {
            manager.notify(DELIVERY_ID, notice)
        }
        displayed = status
        awaitingPermission = !allowed
    }

    private fun noticeBuilder(): Notification.Builder {
        @Suppress("DEPRECATION")
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, DELIVERY_CHANNEL)
            else Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
        val open = PendingIntent.getActivity(this, 0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE)
        if (Build.VERSION.SDK_INT >= 31) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.setSmallIcon(R.drawable.ic_wingbell)
            .setOnlyAlertOnce(true).setShowWhen(false).setOngoing(true)
            .setCategory(Notification.CATEGORY_SERVICE).setContentIntent(open)
    }

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(DELIVERY_CHANNEL, "后台收信", NotificationManager.IMPORTANCE_LOW).apply {
                    setShowBadge(false)
                    setSound(null, null)
                    enableVibration(false)
                }
            )
        }
        refreshNotice()
        InboxRuntime.service = this
        // START_STICKY may restart the process without any activity.
        InboxRuntime.engine(this)
        if (Build.VERSION.SDK_INT >= 24) {
            val listener = object : ConnectivityManager.NetworkCallback() {
                private var initial = connectivity.activeNetwork != null
                override fun onAvailable(network: Network) {
                    val reconnect = !initial
                    initial = false
                    main.post {
                        if (callback !== this) return@post
                        if (reconnect) InboxRuntime.notifications.networkChanged()
                        refreshNotice()
                    }
                }

                override fun onLost(network: Network) {
                    main.post {
                        if (callback !== this || connectivity.activeNetwork != null) return@post
                        refreshNotice()
                    }
                }
            }
            try {
                connectivity.registerDefaultNetworkCallback(listener)
                callback = listener
            } catch (e: RuntimeException) {
                // Socket backoff also handles network recovery on older devices.
                Log.w("WingBell", "Default network monitoring unavailable", e)
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int) = START_STICKY

    override fun onDestroy() {
        releaseWakeLock()
        InboxRuntime.service = null
        callback?.let { connectivity.unregisterNetworkCallback(it) }
        callback = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?) = null
}
