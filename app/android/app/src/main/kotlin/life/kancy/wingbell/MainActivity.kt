package life.kancy.wingbell

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Intent
import android.os.Build
import com.huawei.hms.aaid.HmsInstanceId
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var live: LiveNotifications? = null

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        live?.onNotificationTap()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        live?.detach()
        live = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        live = LiveNotifications(this, engine.dartExecutor.binaryMessenger)
        MethodChannel(engine.dartExecutor.binaryMessenger, "wingbell/theme").setMethodCallHandler { call, result ->
            if (call.method != "tones") {
                result.notImplemented()
            } else if (Build.VERSION.SDK_INT < 31) {
                result.success(null)
            } else {
                val tones = listOf(
                    android.R.color.system_accent1_600, android.R.color.system_accent1_200,
                    android.R.color.system_accent1_100, android.R.color.system_accent1_700,
                    android.R.color.system_accent2_600, android.R.color.system_accent2_200,
                    android.R.color.system_accent2_100, android.R.color.system_accent2_700,
                    android.R.color.system_accent3_600, android.R.color.system_accent3_200,
                    android.R.color.system_accent3_100, android.R.color.system_accent3_700
                )
                result.success(tones.map { getColor(it) })
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val notifications = getSystemService(NotificationManager::class.java)
            for (level in listOf("normal", "high", "urgent")) {
                val importance = if (level == "normal") NotificationManager.IMPORTANCE_DEFAULT else NotificationManager.IMPORTANCE_HIGH
                notifications.createNotificationChannel(NotificationChannel("wingbell_" + level, "WingBell · " + level, importance))
            }
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "wingbell/hms").setMethodCallHandler { call, result ->
            val id = call.arguments as? String
            if (call.method != "token" || id.isNullOrBlank()) {
                result.notImplemented()
            } else {
                Thread {
                    val token = runCatching {
                        HmsInstanceId.getInstance(applicationContext).getToken(id, "HCM")
                    }.getOrNull()
                    runOnUiThread { result.success(token) }
                }.start()
            }
        }
    }
}
