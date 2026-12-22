package life.kancy.wingbell

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

private const val TASKS = "wingbell_tasks"
private const val ALERTS = "wingbell_alerts"
private const val REPLIES = "wingbell_pending_replies"
private const val INPUT = "answer"
private const val ENTRY = 41
private const val LOCAL = "preview"
private const val OPEN_QUESTION = "life.kancy.wingbell.OPEN_QUESTION/"

private fun Context.manager() = getSystemService(NotificationManager::class.java)
private fun Context.replies() = getSharedPreferences(REPLIES, Context.MODE_PRIVATE)
private fun Context.builder(channel: String): Notification.Builder {
    @Suppress("DEPRECATION")
    val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, channel) else Notification.Builder(this)
    return builder.setSmallIcon(R.drawable.ic_wingbell)
        .setColor(Color.rgb(98, 81, 205))
        .setVisibility(Notification.VISIBILITY_PRIVATE)
        .setContentIntent(PendingIntent.getActivity(this, 0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE))
}

private fun Context.confirm(tag: String, title: String, detail: String) {
    val notice = builder(TASKS).setContentTitle(title).setContentText(detail)
        .setAutoCancel(true).setOnlyAlertOnce(true)
    if (Build.VERSION.SDK_INT >= 26) notice.setTimeoutAfter(30000)
    manager().notify(tag, ENTRY, notice.build())
}

// Keep the pending intent explicit. Only the framework-provided RemoteInput is mutable.
// No bearer credentials or server addresses travel through the notification.
class ReplyReceiver : BroadcastReceiver() {
    companion object {
        var wake: (() -> Unit)? = null
    }

    override fun onReceive(context: Context, intent: Intent) {
        val parts = intent.data?.pathSegments ?: return
        if (parts.size != 3) return
        val (device, id, tag) = parts
        val answer = RemoteInput.getResultsFromIntent(intent)?.getCharSequence(INPUT)
            ?.toString()?.trim()?.takeIf { it.isNotEmpty() } ?: return
        if (device == LOCAL) {
            context.confirm(tag, "已收到演示回复", "仅在这台手机上演示，未发送到服务器")
            return
        }
        if (!device.matches(Regex("[a-f0-9]{16}")) || id.toLongOrNull() == null) return
        if (answer.toByteArray().size > 4096) {
            context.confirm(tag, "回复太长", "请打开 WingBell，在消息详情中缩短回复后重试")
            return
        }
        val entry = JSONObject().put("tag", tag).put("text", answer)
            .put("expires", intent.getLongExtra("expires", 0L))
        context.replies().edit().putString("$device/$id", entry.toString()).apply()
        context.confirm(tag, "回复待发送", "打开 WingBell 可继续同步")
        wake?.invoke()
    }
}

class LiveNotifications(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "wingbell/live")
    private val taps = MethodChannel(messenger, "wingbell/notificationTap")
    private val manager = activity.manager()
    private val wake: () -> Unit = { channel.invokeMethod("replyReady", null) }
    private val handler = Handler(Looper.getMainLooper())
    private var preview: Map<*, *>? = null
    private val deliver = Runnable {
        val data = preview ?: return@Runnable
        preview = null
        runCatching { show(data) }.onFailure { android.util.Log.w("WingBell", "Preview notification unavailable") }
    }

    fun onHidden() {
        if (preview != null) {
            handler.removeCallbacks(deliver)
            handler.postDelayed(deliver, 3000)
        }
    }

    fun onVisible() {
        // Returning early cancels the example instead of firing over the app.
        handler.removeCallbacks(deliver)
        preview = null
    }

    init {
        // Flutter drains the initial launch intent once its navigator is ready.
        // The intent identifies a message only. Read its body from the paired inbox.
        taps.setMethodCallHandler { call, result ->
            if (call.method == "takeQuestion") {
                val intent = activity.intent
                val action = intent.action.orEmpty()
                if (action.startsWith(OPEN_QUESTION)) {
                    intent.action = Intent.ACTION_MAIN
                    result.success(action.removePrefix(OPEN_QUESTION))
                } else {
                    result.success(null)
                }
            } else {
                result.notImplemented()
            }
        }
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(TASKS, "任务进度", NotificationManager.IMPORTANCE_DEFAULT).apply {
                setSound(null, null)
                enableVibration(false)
            })
            manager.createNotificationChannel(NotificationChannel(ALERTS, "提醒与快捷回复", NotificationManager.IMPORTANCE_HIGH))
        }
        ReplyReceiver.wake = wake
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "status" -> result.success(status())
                    "alertSettings" -> {
                        val settings = Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName)
                            .putExtra(Settings.EXTRA_CHANNEL_ID, ALERTS)
                        runCatching { activity.startActivity(settings) }.onFailure {
                            activity.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:" + activity.packageName)))
                        }
                        result.success(null)
                    }
                    "previewAfterExit" -> {
                        val data = call.arguments as Map<*, *>
                        require(data["device"] == LOCAL && data["display"] in listOf("question","alert"))
                        manager.cancel(data["tag"] as String, ENTRY)
                        preview = data
                        if (!activity.moveTaskToBack(true)) {
                            preview = null
                            result.error("background", "Cannot leave the app", null)
                        } else {
                            result.success(null)
                        }
                    }
                    "settings" -> {
                        val action = if (Build.VERSION.SDK_INT >= 36)
                            Settings.ACTION_APP_NOTIFICATION_PROMOTION_SETTINGS else Settings.ACTION_APP_NOTIFICATION_SETTINGS
                        val intent = Intent(action).putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName)
                        runCatching { activity.startActivity(intent) }.onFailure {
                            activity.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:" + activity.packageName)))
                        }
                        result.success(null)
                    }
                    "show" -> {
                        show(call.arguments as Map<*, *>)
                        result.success(null)
                    }
                    "cancel" -> {
                        manager.cancel(call.arguments as String, ENTRY)
                        result.success(null)
                    }
                    "pending" -> result.success(pending(call.arguments as String))
                    "resolve" -> {
                        val key = call.argument<String>("key")!!
                        val saved = activity.replies().getString(key, null)
                        if (saved != null) {
                            val tag = JSONObject(saved).getString("tag")
                            activity.replies().edit().remove(key).apply()
                            if (call.argument<Boolean>("sent") == true) {
                                activity.confirm(tag, "已发送回复", "Agent 可在原消息中查看")
                            } else {
                                activity.confirm(tag, "回复未发送", "问题已失效或已回复，请查看收件箱")
                            }
                        }
                        result.success(null)
                    }
                    "clear" -> {
                        activity.replies().edit().clear().apply()
                        manager.cancelAll()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("notification", e.javaClass.simpleName, null)
            }
        }
    }

    fun onNotificationTap() {
        if (activity.intent.action.orEmpty().startsWith(OPEN_QUESTION)) {
            taps.invokeMethod("open", null)
        }
    }

    fun detach() {
        taps.setMethodCallHandler(null)
        onVisible()
        if (ReplyReceiver.wake === wake) ReplyReceiver.wake = null
        channel.setMethodCallHandler(null)
    }

    private fun status(): Map<String, Boolean> {
        val supported = Build.VERSION.SDK_INT >= 36
        val enabled = Build.VERSION.SDK_INT < 24 || manager.areNotificationsEnabled()
        return mapOf(
            "supported" to supported,
            "enabled" to enabled,
            "banner" to (Build.VERSION.SDK_INT < 26 || (manager.getNotificationChannel(ALERTS)?.importance ?: 0) >= NotificationManager.IMPORTANCE_HIGH),
            "allowed" to (supported && manager.canPostPromotedNotifications()),
            "promoted" to (supported && manager.activeNotifications.any {
                it.id == ENTRY && it.notification.flags and Notification.FLAG_PROMOTED_ONGOING != 0
            })
        )
    }

    private fun pending(device: String): List<Map<String, Any>> {
        val prefs = activity.replies()
        val rows = mutableListOf<Map<String, Any>>()
        for ((key, raw) in prefs.all) {
            val entry = JSONObject(raw as String)
            if (entry.getLong("expires") <= System.currentTimeMillis() / 1000) {
                prefs.edit().remove(key).apply()
            } else if (key.startsWith("$device/")) {
                rows.add(mapOf("key" to key, "id" to key.substringAfter('/').toLong(), "text" to entry.getString("text")))
            }
        }
        return rows
    }

    private fun show(data: Map<*, *>) {
        val tag = data["tag"] as String
        val kind = data["display"] as String
        val running = kind == "live"
        val waiting = kind == "question"
        val pendingBuild = waiting && data["activeTask"] == true && Build.VERSION.SDK_INT >= 36
        val alert = kind == "alert" || waiting
        val text = data["text"] as String
        val expires = (data["expires"] as Number).toLong()
        val ttl = expires * 1000 - System.currentTimeMillis()
        if (ttl <= 0) return
        val notice = activity.builder(if (alert) ALERTS else TASKS)
            .setContentTitle(data["title"] as String)
            .setContentText(text)
            .setOngoing(running || pendingBuild)
            .setAutoCancel(!running && !pendingBuild)
            .setOnlyAlertOnce(running)
            .setCategory(if (running) Notification.CATEGORY_PROGRESS else Notification.CATEGORY_MESSAGE)
        if (Build.VERSION.SDK_INT >= 26) notice.setTimeoutAfter(ttl)
        @Suppress("DEPRECATION")
        if (alert && Build.VERSION.SDK_INT < 26) notice.setPriority(Notification.PRIORITY_HIGH)
        if (pendingBuild) {
            notice.addExtras(Bundle().apply { putBoolean("android.requestPromotedOngoing", true) })
            notice.setShortCriticalText("待确认")
        } else if (running) {
            val percent = (data["progress"] as Number).toInt().coerceIn(0, 100)
            if (Build.VERSION.SDK_INT >= 36) {
                // Equivalent to setRequestPromotedOngoing on newer SDKs.
                notice.addExtras(Bundle().apply { putBoolean("android.requestPromotedOngoing", true) })
                notice.setShortCriticalText("$percent%")
                notice.setStyle(Notification.ProgressStyle()
                    .addProgressSegment(Notification.ProgressStyle.Segment(100).setColor(Color.rgb(114, 91, 227)))
                    .setProgress(percent))
            } else {
                notice.setProgress(100, percent, false)
            }
        } else {
            notice.setStyle(Notification.BigTextStyle().bigText(text))
        }
        if (waiting) {
            val open = Intent(activity, MainActivity::class.java)
                .setAction(OPEN_QUESTION + data["device"] + "/" + data["id"])
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            val tap = PendingIntent.getActivity(activity, 0, open,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            notice.setContentIntent(tap)
        }
        if (waiting && Build.VERSION.SDK_INT >= 24) {
            val uri = Uri.Builder().scheme("wingbell").authority("reply")
                .appendPath(data["device"] as String).appendPath(data["id"].toString()).appendPath(tag).build()
            val intent = Intent(activity, ReplyReceiver::class.java).setData(uri).putExtra("expires", expires)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            val pending = PendingIntent.getBroadcast(activity, 0, intent, flags)
            val input = RemoteInput.Builder(INPUT).setLabel("输入回复").build()
            val reply = Notification.Action.Builder(Icon.createWithResource(activity, R.drawable.ic_wingbell),
                "回复", pending).addRemoteInput(input)
            if (Build.VERSION.SDK_INT >= 28) reply.setSemanticAction(Notification.Action.SEMANTIC_ACTION_REPLY)
            if (Build.VERSION.SDK_INT >= 31) reply.setAuthenticationRequired(true)
            notice.addAction(reply.build())
        }
        manager.notify(tag, ENTRY, notice.build())
    }
}
