package life.kancy.wingbell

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
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log

private const val DELIVERY_ID = 43
private const val DELIVERY_CHANNEL = "wingbell_delivery"
private const val EXIT = "life.kancy.wingbell.EXIT"

// A stale notification action must never start a new receiver service.
class InboxActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != EXIT) return
        val service = InboxRuntime.service ?: return
        InboxRuntime.exit()
        service.stopSelf()
    }
}

internal data class InboxStatus(
    val connection: String = "disconnected",
    val read: Int = 0,
    val unread: Int = 0,
    val pending: Int = 0,
)

internal object InboxRuntime {
    lateinit var mailbox: Mailbox
    var status: InboxStatus? = null
        private set
    private var visible = false
    private var exited = false
    var service: InboxService? = null
    var onExit: (() -> Unit)? = null

    fun setVisible(context: Context, value: Boolean) {
        visible = value
        if (value) exited = false
        if (value && status != null) start(context)
    }

    fun exit() {
        exited = true
        status = null
        mailbox.suspendDelivery()
        onExit?.invoke()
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

    private fun exitAction(): Notification.Action {
        val intent = Intent(this, InboxActionReceiver::class.java).setAction(EXIT)
        val pending = PendingIntent.getBroadcast(this, 0, intent, PendingIntent.FLAG_IMMUTABLE)
        val icon = Icon.createWithResource(this, android.R.drawable.ic_menu_close_clear_cancel)
        return Notification.Action.Builder(icon, UiText.exit, pending).build()
    }

    fun refreshNotice(force: Boolean = false) {
        val current = InboxRuntime.status ?: InboxStatus()
        val offline = connectivity.activeNetwork == null
        val status = if (offline) current.copy(connection = "disconnected") else current
        val manager = getSystemService(NotificationManager::class.java)
        val allowed = Build.VERSION.SDK_INT < 24 || manager.areNotificationsEnabled()
        if (!force && displayed == status && !(awaitingPermission && allowed)) return
        val label = when (status.connection) {
            "connected" -> UiText.connected
            "reconnecting" -> UiText.reconnecting
            else -> UiText.disconnected
        }
        val notice = noticeBuilder().setContentTitle(UiText.appTitle(label))
            .setContentText(UiText.messageCounts(status.read, status.unread, status.pending))
            .addAction(exitAction())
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

    private fun registerChannel() {
        if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(DELIVERY_CHANNEL, UiText.background, NotificationManager.IMPORTANCE_LOW).apply {
                    setShowBadge(false)
                    setSound(null, null)
                    enableVibration(false)
                }
            )
        }
    }

    fun languageChanged() {
        registerChannel()
        refreshNotice(force = true)
    }

    override fun onCreate() {
        super.onCreate()
        registerChannel()
        refreshNotice()
        InboxRuntime.service = this
        // START_STICKY may restart the process without any activity.
        InboxRuntime.mailbox.start()
        if (Build.VERSION.SDK_INT >= 24) {
            val listener = object : ConnectivityManager.NetworkCallback() {
                private var initial = connectivity.activeNetwork != null
                override fun onAvailable(network: Network) {
                    val reconnect = !initial
                    initial = false
                    main.post {
                        if (callback !== this) return@post
                        if (reconnect) InboxRuntime.mailbox.reconnect()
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
        InboxRuntime.service = null
        callback?.let { connectivity.unregisterNetworkCallback(it) }
        callback = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?) = null
}
