package life.kancy.wingbell

import android.content.Context
import android.content.Intent
import android.os.Build
import com.huawei.hms.aaid.HmsInstanceId
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun provideFlutterEngine(context: Context) = InboxRuntime.engine(context)

    override fun shouldDestroyEngineWithHost() = false

    override fun onResume() {
        super.onResume()
        InboxRuntime.setVisible(applicationContext, true)
    }

    override fun onPause() {
        InboxRuntime.setVisible(applicationContext, false)
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        InboxRuntime.notifications.onNotificationTap()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        InboxRuntime.notifications.detach(this)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        InboxRuntime.notifications.attach(this)
        val app = applicationContext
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
                result.success(tones.map { app.getColor(it) })
            }
        }
        val main = android.os.Handler(android.os.Looper.getMainLooper())
        MethodChannel(engine.dartExecutor.binaryMessenger, "wingbell/hms").setMethodCallHandler { call, result ->
            val id = call.arguments as? String
            if (call.method != "token" || id.isNullOrBlank()) {
                result.notImplemented()
            } else {
                Thread {
                    val token = runCatching {
                        HmsInstanceId.getInstance(app).getToken(id, "HCM")
                    }.getOrNull()
                    main.post { result.success(token) }
                }.start()
            }
        }
    }
}
