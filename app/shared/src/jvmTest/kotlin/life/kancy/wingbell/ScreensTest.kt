@file:OptIn(androidx.compose.ui.ExperimentalComposeUiApi::class)
package life.kancy.wingbell

import androidx.compose.material3.darkColorScheme
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.unit.Density
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
import org.jetbrains.skia.EncodedImageFormat
import java.io.File
import kotlin.test.*

private class MemoryDevice(private val account: Account?, private val mail: Mail) : Device {
    val saved = mutableMapOf("release.day" to dayOf(epoch()).toString())
    override val platform = "android"
    override val glass = true
    override val version = "0.1.5-test"
    override fun loadAccount() = account?.encode()?.toString()
    override fun saveAccount(value: String) {}
    override fun loadMail(id: String) = mail.encode().toString()
    override fun saveMail(id: String, data: String) {}
    override fun preference(key: String) = saved[key]
    override fun setPreference(key: String, value: String) { saved[key] = value }
    override fun open(url: String) = true
    override fun settings(kind: String) = true
    override fun scan(result: (String?) -> Unit) {}
    override fun pickAvatar(result: (String?) -> Unit) {}
    override fun qr(text: String): ByteArray? = null
}

private class ScriptedGateway(private val answers: Map<String, String>) : Gateway {
    val calls = mutableListOf<Pair<String, Row?>>()
    val paths = mutableListOf<String>()
    override suspend fun call(base: String, token: String, method: String, path: String, body: Row?): JsonElement {
        calls.add("$method ${path.substringBefore('?')}" to body)
        paths.add(path)
        return Json.parseToJsonElement(answers["$method ${path.substringBefore('?')}"] ?: throw ApiError(404))
    }
    override suspend fun listen(account: Account, hint: suspend () -> Unit) { hint(); awaitCancellation() }
}

/** Renders the real UI off-screen. Set WINGBELL_SCREENSHOTS to a directory to keep the images. */
class ScreensTest {
    private val now = epoch()
    private fun row(text: String) = Json.parseToJsonElement(text).jsonObject
    private fun message(id: Int, channel: String, title: String, body: String, more: String = "") = row(buildJsonObject {
        put("id", id); put("created", now - (100 - id) * 1900L); put("expires", now + 90000)
        put("channel", channel); put("title", title); put("body", body)
    }.toString().dropLast(1) + more + "}")
    private val article = """
        ## 构建完成
        共 **42** 项测试，耗时 `3m 12s`，详见 [报告](https://example.org/report)。

        1. 编译
        2. 测试
           - 单元测试
           - [x] 集成测试

        > 发布前请确认版本号。

        | 平台 | 状态 |
        |---|---|
        | Android | 通过 |
        | iOS | ~~失败~~ 通过 |

        ```kotlin
        fun main() {
            println("hi")
        }
        ```
        ![预览](https://example.org/a.png)
    """.trimIndent()
    private val mail = Mail(
        items = listOf(
            message(90, "构建助手", "是否发布 0.2.0？", "所有检查已通过，确认后开始发布。", ""","display":"question","choices":["发布","稍后再说"],"avatar_ref":"a""""),
            message(89, "构建助手", "发布流水线", "正在上传安装包", ""","display":"live","progress":64,"task_id":"t","avatar_ref":"a","read":true"""),
            message(88, "构建助手", "构建完成", article, ""","avatar_ref":"a""""),
            message(87, "构建助手", "请继续", "请继续下一步", ""","avatar_ref":"a","from_user":true,"read":true,"peer_received":true"""),
            message(60, "审查助手", "发现一个高风险问题", "请尽快查看 `Mailbox.kt`。", ""","avatar_ref":"b","priority":"urgent""""),
            message(50, "构建助手", "移交", "请审查这次改动。", ""","avatar_ref":"a","peer_thread":"g","peer_from":"构建助手","peer_to":"审查助手","peer_subject":"移交审查","peer_received":true,"mentions":["审查助手"],"quote":{"author":"user","text":"先看协议部分"}"""),
            message(30, "general", "备份完成", "备份完成", ""","read":true""")
        ),
        groups = listOf(row("""{"id":"g","name":"构建与审查","created":$now,"members":[{"ref":"a","channel":"构建助手","message_id":88},{"ref":"b","channel":"审查助手","message_id":60}]}""")),
        avatars = row("""{"a":"robot","b":"fox"}"""), cursor = 90
    )
    private val account = Account("https://push.example.com/", "a".repeat(16), "b".repeat(64), true,
        listOf(row("""{"id":"${"c".repeat(16)}","url":"https://old.example.com/"}""")))
    private val answers = mapOf(
        "PUT /v1/device" to """{"admin":true,"routes":["fcm"]}""",
        "GET /v1/messages" to """{"messages":[]}""", "POST /v1/ack" to "{}", "POST /v1/reply" to "{}",
        "GET /v1/keys" to """[{"id":"0123456789abcdef","name":"工作电脑","created":$now},{"id":"00000000legacy00","name":"默认","legacy":true},{"id":"0123456700000000","name":"旧手机","created":$now,"device":"${"9".repeat(16)}","device_removed":true}]""",
        "GET /v1/me/devices" to """[{"id":"${"a".repeat(16)}","created_at":$now},{"id":"${"d".repeat(16)}","created_at":0,"keys":2}]""",
        "DELETE /v1/me/devices/${"d".repeat(16)}" to "{}",
        "GET /v1/admin/users" to """[{"id":"u1","name":"小林","devices":1,"codes":1}]""",
        "GET /v1/admin/users/u1/codes" to """[{"id":"c1","code":"${"e".repeat(32)}","expires":${now + 3600}}]""",
        "GET /v1/admin/users/u1/devices" to """[{"id":"${"f".repeat(16)}","created_at":$now}]""",
        "GET /v1/admin/update" to """{"state":"available","current":"v0.1.4","latest":"v0.1.5","arch":"amd64"}"""
    )

    private inner class Ui(paired: Boolean = true, dark: Boolean = false, val width: Int = 400, val height: Int = 860, route: String? = null) {
        val gateway = ScriptedGateway(answers)
        // Compose is not thread-safe, so everything runs between frames on the test thread, as on a device.
        private val work = java.util.concurrent.ConcurrentLinkedQueue<Runnable>()
        private val dispatcher = object : CoroutineDispatcher() {
            override fun dispatch(context: kotlin.coroutines.CoroutineContext, block: Runnable) { work.add(block) }
        }
        private fun runPending() { while (true) (work.poll() ?: return).run() }
        val inbox = Mailbox(MemoryDevice(account.takeIf { paired }, mail), gateway, dispatcher)
        private var clock = 0L
        val scene = ImageComposeScene(width * 2, height * 2, Density(2f), dispatcher).also {
            runBlocking { inbox.restore() }
            it.setContent {
                if (route == null) WingBell(inbox, if (dark) darkColorScheme() else null)
                else androidx.compose.material3.Surface { SettingsPage(route, inbox, inbox.current, {}, {}, {}) }
            }
        }
        fun settle(frames: Int = 20): org.jetbrains.skia.Image {
            var image = scene.render(clock)
            repeat(frames) { java.lang.Thread.sleep(4); runPending(); clock += 48_000_000; image = scene.render(clock) }
            return image
        }
        fun shot(name: String) {
            val image = settle()
            System.getenv("WINGBELL_SCREENSHOTS")?.let {
                File(it).mkdirs()
                File(it, "$name.png").writeBytes(image.encodeToData(EncodedImageFormat.PNG)!!.bytes)
            }
        }
        fun tap(x: Int, y: Int, hold: Int = 1) {
            val at = Offset(x * 2f, y * 2f)
            scene.sendPointerEvent(PointerEventType.Press, at, timeMillis = clock / 1_000_000)
            settle(hold)
            // The long press timeout runs in real time.
            if (hold > 1) { java.lang.Thread.sleep(600); settle() }
            scene.sendPointerEvent(PointerEventType.Release, at, timeMillis = clock / 1_000_000)
            settle()
        }
        fun close() { inbox.stop(); scene.close() }
    }

    @Test fun inboxAndSettings() {
        val ui = Ui()
        ui.shot("list")
        ui.tap(60, 100, hold = 2); ui.shot("list-selected")
        ui.close()
    }
    @Test fun dark() { Ui(dark = true).run { shot("list-dark"); tap(200, 100); shot("thread-dark"); close() } }
    @Test fun pairing() { Ui(paired = false).run { shot("pair"); tap(255, 527); shot("pair-form"); close() } }
    @Test fun thread() { Ui().run { tap(200, 100); shot("thread"); close() } }
    @Test fun wide() { Ui(width = 1100, height = 760).run { shot("wide"); tap(150, 100); shot("wide-thread"); close() } }
    @Test fun questionReply() {
        val ui = Ui()
        ui.tap(200, 100)
        ui.tap(200, 720)
        ui.shot("reply")
        assertTrue(ui.gateway.calls.none { it.first == "POST /v1/reply" })
        ui.tap(60, 748)
        ui.shot("reply-choice")
        assertTrue(ui.gateway.calls.none { it.first == "POST /v1/reply" }, "Choosing an option must not send it")
        ui.tap(351, 816)
        ui.shot("reply-sent")
        assertEquals("发布", ui.gateway.calls.single { it.first == "POST /v1/reply" }.second?.str("text"))
        assertTrue(ui.inbox.current.mail.items.first { it.num("id") == 90L }.yes("answered"))
        ui.close()
    }
    @Test fun reader() {
        val ui = Ui(height = 1100)
        ui.tap(200, 100)
        ui.tap(200, 700)
        ui.shot("reader")
        assertTrue(ui.inbox.current.mail.items.first { it.num("id") == 88L }.yes("read"))
        ui.close()
    }
    @Test fun groupThread() { Ui().run { tap(200, 265); shot("group"); tap(364, 30); shot("group-menu"); tap(300, 80); shot("group-edit"); close() } }
    @Test fun selectMessage() { Ui().run { tap(200, 100); tap(200, 450, hold = 2); shot("message-selected"); close() } }
    @Test fun search() { Ui().run { tap(357, 818); shot("search"); close() } }
    @Test fun tabs() { Ui().run { tap(165, 818); shot("pending"); tap(260, 818); shot("settings"); close() } }
    @Test fun wideSettings() { Ui(width = 1100, height = 1300).run { tap(247, 1258); shot("wide-settings"); close() } }
    @Test fun management() {
        for (route in listOf("about", "keys", "devices", "users", "update", "licenses", "history/" + "c".repeat(16))) Ui(route = route).run {
            shot("page-" + route.substringBefore('/'))
            if (route == "users") { tap(200, 160); shot("page-user") }
            close()
        }
    }
    @Test fun removeDeviceWithKeys() {
        val ui = Ui(route = "devices")
        ui.settle()
        ui.tap(350, 228); ui.shot("device-menu")
        ui.tap(320, 332); ui.shot("device-remove")
        ui.tap(76, 455); ui.tap(283, 542); ui.shot("device-removed")
        assertEquals("/v1/me/devices/${"d".repeat(16)}?revoke_keys=1", ui.gateway.paths.last { "devices/" in it })
        ui.close()
    }
    @Test fun scanner() {
        for (state in CameraState.entries) {
            val scene = ImageComposeScene(800, 1720, Density(2f)) {
                ScannerOverlay(state, "未识别到有效的羽铃配对码", state == CameraState.Unavailable, {}, {}, {})
            }
            val image = scene.render(0)
            System.getenv("WINGBELL_SCREENSHOTS")?.let {
                File(it).mkdirs()
                File(it, "scanner-$state.png").writeBytes(image.encodeToData(EncodedImageFormat.PNG)!!.bytes)
            }
            scene.close()
        }
    }
}
