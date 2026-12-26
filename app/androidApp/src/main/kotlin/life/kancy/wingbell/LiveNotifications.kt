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
import android.util.Log
import org.json.JSONObject
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

private const val TASKS = "wingbell_tasks"
private const val ALERTS = "wingbell_alerts"
private const val REPLIES = "wingbell_pending_replies"
private const val INPUT = "answer"
private const val ENTRY = 41
private const val REPLY_ENTRY = 42
private const val FINISHED_ENTRY = 44
private const val FINISH_DISPLAY_MS = 3_000L
private const val FINISH_FALLBACK_MS = FINISH_DISPLAY_MS + 2_000L
private const val OPEN_QUESTION = "life.kancy.wingbell.OPEN_QUESTION/"

private fun Context.manager() = getSystemService(NotificationManager::class.java)
private fun Context.replies() = getSharedPreferences(REPLIES, Context.MODE_PRIVATE)
private fun Context.accent(): Int =
    if (Build.VERSION.SDK_INT >= 31) getColor(android.R.color.system_accent1_600)
    else Color.rgb(98, 81, 205)

private fun Context.builder(channel: String): Notification.Builder {
    @Suppress("DEPRECATION")
    val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, channel) else Notification.Builder(this)
    return builder.setSmallIcon(R.drawable.ic_wingbell)
        .setColor(accent())
        .setVisibility(Notification.VISIBILITY_PRIVATE)
        .setContentIntent(PendingIntent.getActivity(this, 0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE))
}

private fun Context.confirm(tag: String, title: String, detail: String) {
    manager().cancel(tag, REPLY_ENTRY)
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
        val answer = (intent.getStringExtra("choice")
            ?: RemoteInput.getResultsFromIntent(intent)?.getCharSequence(INPUT)?.toString())
            ?.trim()?.takeIf { it.isNotEmpty() } ?: return
        if (intent.getLongExtra("expires", 0L) <= System.currentTimeMillis() / 1000) return
        if (!device.matches(Regex("[a-f0-9]{16}")) || id.toLongOrNull() == null) return
        if (answer.toByteArray().size > 4096) {
            context.confirm(tag, UiText.replyTooLong, UiText.shortenReply)
            return
        }
        val entry = JSONObject().put("tag", tag).put("text", answer)
            .put("expires", intent.getLongExtra("expires", 0L))
        context.replies().edit().putString("$device/$id", entry.toString()).apply()
        context.confirm(tag, UiText.replyQueued, UiText.resumeSync)
        wake?.invoke()
    }
}

internal class LiveNotifications(private val context: Context, val mailbox: Mailbox) {
    private val manager = context.manager()
    private val main = Handler(Looper.getMainLooper())
    private val pendingFinishes = mutableMapOf<String, Runnable>()
    private var draining = false
    private val scope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.Dispatchers.Main + kotlinx.coroutines.SupervisorJob())
    init {
        refreshChannels()
        ReplyReceiver.wake = { drain() }
    }

    fun refreshChannels() {
        if (Build.VERSION.SDK_INT >= 26) {
            for (level in listOf("normal", "high", "urgent")) {
                val importance = if (level == "normal") NotificationManager.IMPORTANCE_DEFAULT else NotificationManager.IMPORTANCE_HIGH
                val label = when (level) {
                    "urgent" -> UiText.urgentMessages
                    "high" -> UiText.importantMessages
                    else -> UiText.normalMessages
                }
                manager.createNotificationChannel(NotificationChannel("wingbell_$level", label, importance))
            }
            manager.createNotificationChannel(NotificationChannel(TASKS, UiText.taskProgress, NotificationManager.IMPORTANCE_DEFAULT).apply {
                setSound(null, null)
                enableVibration(false)
            })
            manager.createNotificationChannel(NotificationChannel(ALERTS, UiText.alerts, NotificationManager.IMPORTANCE_HIGH))
        }
    }

    fun drain() {
        val snapshot = mailbox.current
        val account = snapshot.account ?: return
        if (draining || !snapshot.linked) return
        draining = true
        scope.launch {
            try {
                for (row in pending(account.id)) {
                    if (mailbox.current.account?.id != account.id) break
                    val key = row["key"] as String
                    val prefs = context.replies()
                    val entry = prefs.getString(key, null) ?: continue
                    try {
                        mailbox.reply(row["id"] as Long, row["text"] as String)
                        if (prefs.getString(key, null) == entry) prefs.edit().remove(key).apply()
                        context.confirm(JSONObject(entry).getString("tag"), UiText.replySent, UiText.agentCanRead)
                    } catch (e: ApiError) {
                        // The question can no longer be answered; retrying would loop forever.
                        if (e.status !in listOf(400, 404, 409, 410)) break
                        if (prefs.getString(key, null) == entry) prefs.edit().remove(key).apply()
                        context.confirm(JSONObject(entry).getString("tag"), UiText.replyFailed, UiText.checkInbox)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        break
                    }
                }
            } finally { draining = false }
        }
    }

    fun cancel(tag: String) {
        cancelFinish(tag)
        for (id in listOf(ENTRY, REPLY_ENTRY, FINISHED_ENTRY)) manager.cancel(tag, id)
    }
    fun dismissMessages(device: String) {
        val prefix = "$device/"
        pendingFinishes.keys.filter { it.startsWith(prefix) }.forEach(::cancelFinish)
        for (notice in manager.activeNotifications) {
            if (notice.tag?.startsWith(prefix) == true) manager.cancel(notice.tag, notice.id)
        }
    }
    fun clear() {
        pendingFinishes.values.forEach { main.removeCallbacks(it) }
        pendingFinishes.clear()
        context.replies().edit().clear().apply()
        manager.cancelAll()
    }

    private fun pending(device: String): List<Map<String, Any>> {
        val prefs = context.replies()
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

    private fun cancelFinish(tag: String) {
        pendingFinishes.remove(tag)?.let { main.removeCallbacks(it) }
    }

    private fun finishTask(tag: String, text: String, expiresAt: Long, result: Notification.Builder) {
        fun postResult() {
            // Keep the ordinary result separate so vendor UIs retire the live card.
            manager.cancel(tag, ENTRY)
            val remaining = expiresAt - System.currentTimeMillis()
            if (remaining <= 0) return
            if (Build.VERSION.SDK_INT >= 26) result.setTimeoutAfter(remaining)
            manager.notify(tag, FINISHED_ENTRY, result.build())
        }

        // Never promote a standalone result or revive a dismissed task on sync.
        if (Build.VERSION.SDK_INT < 36 || manager.activeNotifications.none {
                it.tag == tag && it.id == ENTRY &&
                    (it.notification.flags and Notification.FLAG_PROMOTED_ONGOING) != 0
            }) {
            postResult()
            return
        }
        val ttl = expiresAt - System.currentTimeMillis()
        if (ttl <= 0) {
            manager.cancel(tag, ENTRY)
            return
        }
        val ending = context.builder(TASKS)
            .setContentTitle(UiText.taskEndedTitle)
            .setContentText(text)
            .setShortCriticalText(UiText.taskEnded)
            .setOngoing(true).setOnlyAlertOnce(true)
            // A simultaneous timeout and cancel can expire another task on ColorOS.
            // Use the OS timeout only as a fallback if the process stops.
            .setTimeoutAfter(minOf(ttl, FINISH_FALLBACK_MS))
            .addExtras(Bundle().apply { putBoolean("android.requestPromotedOngoing", true) })
        manager.notify(tag, ENTRY, ending.build())
        if (ttl <= FINISH_DISPLAY_MS) return
        val finish = Runnable {
            pendingFinishes.remove(tag)
            try {
                postResult()
            } catch (e: RuntimeException) {
                Log.w("WingBell", "Unable to post task result", e)
            }
        }
        pendingFinishes[tag] = finish
        main.postDelayed(finish, FINISH_DISPLAY_MS)
    }

    fun show(data: Map<*, *>) {
        val tag = data["tag"] as String
        val kind = data["display"] as String
        val running = kind == "live"
        val waiting = kind == "question"
        val active = data["activeTask"] == true
        val taskAlert = kind == "alert" && active && Build.VERSION.SDK_INT >= 36
        val alert = kind == "alert" || waiting
        val text = data["text"] as String
        val expires = (data["expires"] as Number).toLong()
        val ttl = expires * 1000 - System.currentTimeMillis()
        if (ttl <= 0) return
        cancelFinish(tag)
        if (!waiting) manager.cancel(tag, REPLY_ENTRY)
        if (active && kind != "done") manager.cancel(tag, FINISHED_ENTRY)
        val channelId = when {
            kind == "message" -> when (data["priority"]) {
                "urgent" -> "wingbell_urgent"
                "high" -> "wingbell_high"
                else -> "wingbell_normal"
            }
            alert -> ALERTS
            else -> TASKS
        }
        val notice = context.builder(channelId)
            .setContentTitle(data["title"] as String)
            .setContentText(text)
            .setOngoing(running || taskAlert)
            .setAutoCancel(!running && !taskAlert)
            .setOnlyAlertOnce(running)
            .setCategory(if (waiting || kind == "message") Notification.CATEGORY_MESSAGE else if (running || taskAlert) Notification.CATEGORY_PROGRESS else Notification.CATEGORY_REMINDER)
        if (Build.VERSION.SDK_INT >= 26) notice.setTimeoutAfter(ttl)
        @Suppress("DEPRECATION")
        if (alert && Build.VERSION.SDK_INT < 26) notice.setPriority(Notification.PRIORITY_HIGH)
        if (taskAlert) {
            notice.addExtras(Bundle().apply { putBoolean("android.requestPromotedOngoing", true) })
            notice.setShortCriticalText(UiText.running)
        } else if (running) {
            val percent = (data["progress"] as Number).toInt().coerceIn(0, 100)
            if (Build.VERSION.SDK_INT >= 36) {
                // Equivalent to setRequestPromotedOngoing on newer SDKs.
                notice.addExtras(Bundle().apply { putBoolean("android.requestPromotedOngoing", true) })
                notice.setShortCriticalText("$percent%")
                notice.setStyle(Notification.ProgressStyle()
                    .addProgressSegment(Notification.ProgressStyle.Segment(100).setColor(context.accent()))
                    .setProgress(percent))
            } else {
                notice.setProgress(100, percent, false)
            }
        } else {
            notice.setStyle(Notification.BigTextStyle().bigText(text))
        }
        if (waiting) {
            val open = Intent(context, MainActivity::class.java)
                .setAction(OPEN_QUESTION + data["device"] + "/" + data["id"])
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            val tap = PendingIntent.getActivity(context, 0, open,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            notice.setContentIntent(tap)
            // A promoted task panel may hide RemoteInput. Keep the conversation
            // in a regular notification with its own expandable action row.
            if (active && Build.VERSION.SDK_INT >= 36 && manager.canPostPromotedNotifications()) {
                val task = context.builder(TASKS)
                    .setContentTitle(data["title"] as String)
                    .setContentText(UiText.expandQuestion)
                    .setOngoing(true).setOnlyAlertOnce(true).setTimeoutAfter(ttl)
                    .setShortCriticalText(UiText.awaiting).setContentIntent(tap)
                    .addExtras(Bundle().apply { putBoolean("android.requestPromotedOngoing", true) })
                manager.notify(tag, ENTRY, task.build())
            } else {
                manager.cancel(tag, ENTRY)
            }
            if (Build.VERSION.SDK_INT >= 24) {
                @Suppress("DEPRECATION")
                val thread = Notification.MessagingStyle(UiText.me)
                    .addMessage(text, System.currentTimeMillis(), data["title"] as String)
                notice.setStyle(thread)
            }
        }
        if (waiting && Build.VERSION.SDK_INT >= 24) {
            val uri = Uri.Builder().scheme("wingbell").authority("reply")
                .appendPath(data["device"] as String).appendPath(data["id"].toString()).appendPath(tag).build()
            val intent = Intent(context, ReplyReceiver::class.java).setData(uri).putExtra("expires", expires)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            val pending = PendingIntent.getBroadcast(context, 0, intent, flags)
            val input = RemoteInput.Builder(INPUT).setLabel(UiText.typeReply).setAllowFreeFormInput(true).build()
            val reply = Notification.Action.Builder(Icon.createWithResource(context, R.drawable.ic_wingbell),
                UiText.reply, pending).addRemoteInput(input)
            if (Build.VERSION.SDK_INT >= 28) reply.setSemanticAction(Notification.Action.SEMANTIC_ACTION_REPLY)
            if (Build.VERSION.SDK_INT >= 31) reply.setAuthenticationRequired(true)
            notice.addAction(reply.build())
            val choices = (data["choices"] as? List<*>)?.filterIsInstance<String>().orEmpty()
            for ((index, label) in choices.take(2).withIndex()) {
                val choose = Intent(intent).setAction("wingbell.choice.$index").putExtra("choice", label)
                val action = Notification.Action.Builder(
                    Icon.createWithResource(context, R.drawable.ic_wingbell), label,
                    PendingIntent.getBroadcast(context, 0, choose,
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
                if (Build.VERSION.SDK_INT >= 31) action.setAuthenticationRequired(true)
                notice.addAction(action.build())
            }
        }
        if (kind == "done") {
            finishTask(tag, text, expires * 1000, notice)
        } else {
            manager.notify(tag, if (waiting) REPLY_ENTRY else ENTRY, notice.build())
        }
    }
}
