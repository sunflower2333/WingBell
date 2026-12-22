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

    override fun onStart() {
        super.onStart()
        live?.onVisible()
    }

    override fun onStop() {
        super.onStop()
        live?.onHidden()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        live?.detach()
        live = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        live = LiveNotifications(this, engine.dartExecutor.binaryMessenger)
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
