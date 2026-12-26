package life.kancy.wingbell

import android.content.Context
import android.os.Build
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import com.heytap.msp.push.HeytapPushManager
import com.heytap.msp.push.callback.ICallBackResultService
import com.heytap.msp.push.mode.DataMessage
import com.hihonor.push.sdk.*
import com.vivo.push.PushClient
import com.vivo.push.PushConfig
import com.vivo.push.listener.IPushQueryActionListener
import com.vivo.push.model.UnvarnishedMessage
import com.xiaomi.mipush.sdk.MiPushClient
import com.xiaomi.mipush.sdk.MiPushMessage
import kotlinx.coroutines.*

private fun Context.bell() = applicationContext as BellApplication

internal fun BellApplication.registerPush() {
    if(BuildConfig.FIREBASE_ANDROID_APP_ID.isNotBlank() && BuildConfig.FIREBASE_ANDROID_API_KEY.isNotBlank()) {
        runCatching {
            if(FirebaseApp.getApps(this).isEmpty()) FirebaseApp.initializeApp(this,FirebaseOptions.Builder()
                .setProjectId(BuildConfig.FIREBASE_PROJECT_ID)
                .setApplicationId(BuildConfig.FIREBASE_ANDROID_APP_ID)
                .setApiKey(BuildConfig.FIREBASE_ANDROID_API_KEY)
                .setGcmSenderId(BuildConfig.FIREBASE_SENDER_ID).build())
            FirebaseMessaging.getInstance().token.addOnSuccessListener { onToken("fcm",it) }
        }
    }
    val brand=listOf(Build.BRAND,Build.MANUFACTURER).map { it.lowercase() }
    scope.launch {
        try {
            when {
                brand.any { it in listOf("xiaomi","poco","redmi") } && BuildConfig.MI_APP_ID.isNotBlank() -> {
                    MiPushClient.registerPush(this@registerPush,BuildConfig.MI_APP_ID,BuildConfig.MI_APP_KEY)
                    repeat(10) {
                        val token=MiPushClient.getRegId(this@registerPush)
                        if(!token.isNullOrBlank()) { onToken("xiaomi",token);return@launch }
                        delay(2000)
                    }
                }
                brand.any { it in listOf("oppo","realme","oneplus") } && BuildConfig.OPPO_APP_KEY.isNotBlank() -> {
                    HeytapPushManager.init(this@registerPush,false)
                    if(HeytapPushManager.isSupportPush(this@registerPush))
                        HeytapPushManager.register(this@registerPush,BuildConfig.OPPO_APP_KEY,BuildConfig.OPPO_CLIENT_SECRET,object:ICallBackResultService {
                            override fun onRegister(responseCode:Int,registerId:String?,packageName:String?,miniPackageName:String?){
                                if(responseCode==0)onToken("oppo",registerId)
                            }
                            override fun onUnRegister(responseCode:Int,packageName:String?,miniPackageName:String?) {}
                            override fun onSetPushTime(responseCode:Int,pushTime:String?) {}
                            override fun onGetPushStatus(responseCode:Int,status:Int) {}
                            override fun onGetNotificationStatus(responseCode:Int,status:Int) {}
                            override fun onError(errorCode:Int,message:String,packageName:String,miniProgramPkg:String) {}
                        })
                }
                "honor" in brand && BuildConfig.HONOR_APP_ID.isNotBlank() -> {
                    val client=HonorPushClient.getInstance()
                    client.init(this@registerPush,true)
                    client.getPushToken(object:HonorPushCallback<String?> {
                        override fun onSuccess(token:String?)=onToken("honor",token)
                        override fun onFailure(errorCode:Int,errorString:String?) {}
                    })
                }
                "huawei" in brand && BuildConfig.HUAWEI_APP_ID.isNotBlank() -> {
                    val token=withContext(Dispatchers.IO) {
                        com.huawei.hms.aaid.HmsInstanceId.getInstance(this@registerPush).getToken(BuildConfig.HUAWEI_APP_ID,"HCM")
                    }
                    onToken("huawei",token)
                }
                brand.any { it=="vivo" || it=="iqoo" } && BuildConfig.VIVO_APP_ID.isNotBlank() -> {
                    val client=PushClient.getInstance(this@registerPush)
                    client.initialize(PushConfig.Builder().agreePrivacyStatement(true).build())
                    client.turnOnPush { state ->
                        if(state==0)client.getRegId(object:IPushQueryActionListener {
                            override fun onSuccess(regid:String?)=onToken("vivo",regid)
                            override fun onFail(errerCode:Int?) {}
                        })
                    }
                }
            }
        } catch(e:Exception) {
            if(e is CancellationException)throw e
            // A missing system push service does not disable WebSocket delivery.
        }
    }
}

class FirebaseReceiver:FirebaseMessagingService(){
    override fun onNewToken(token:String)=bell().onToken("fcm",token)
    override fun onMessageReceived(message:RemoteMessage)=bell().inbox.wake()
}
class HonorReceiver:HonorMessageService(){
    override fun onNewToken(token:String?)=bell().onToken("honor",token)
    override fun onMessageReceived(msg:HonorPushDataMsg)=bell().inbox.wake()
}
class HuaweiReceiver:com.huawei.hms.push.HmsMessageService(){
    override fun onNewToken(token:String?)=bell().onToken("huawei",token)
    override fun onMessageReceived(msg:com.huawei.hms.push.RemoteMessage?)=bell().inbox.wake()
}
class VivoReceiver:com.vivo.push.sdk.OpenClientPushMessageReceiver(){
    override fun onReceiveRegId(context:Context?,token:String?){context?.bell()?.onToken("vivo",token)}
    override fun onTransmissionMessage(context:Context?,msg:UnvarnishedMessage){context?.bell()?.inbox?.wake()}
}
class XiaomiReceiver:com.xiaomi.mipush.sdk.PushMessageReceiver(){
    override fun onNotificationMessageClicked(context:Context?,message:MiPushMessage?){context?.bell()?.inbox?.wake()}
    override fun onNotificationMessageArrived(context:Context?,message:MiPushMessage?){context?.bell()?.inbox?.wake()}
    override fun onReceivePassThroughMessage(context:Context?,message:MiPushMessage?){context?.bell()?.inbox?.wake()}
}
class OppoReceiver:com.heytap.msp.push.service.DataMessageCallbackService(){
    override fun processMessage(context:Context?,message:DataMessage?){context?.bell()?.inbox?.wake()}
}
class ColorReceiver:com.heytap.msp.push.service.CompatibleDataMessageCallbackService(){
    override fun processMessage(context:Context?,message:DataMessage?){context?.bell()?.inbox?.wake()}
}
