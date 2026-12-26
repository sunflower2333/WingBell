@file:OptIn(androidx.compose.ui.ExperimentalComposeUiApi::class)
package life.kancy.wingbell

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.unit.Density
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
import org.jetbrains.skia.EncodedImageFormat
import java.awt.event.KeyEvent as AwtKeyEvent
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
    override fun historyPath(id: String) = ":memory:"
    override fun removeLegacyMail(id: String) {}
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
    override suspend fun call(base: String, token: String, method: String, path: String, body: Row?): JsonElement {
        calls.add("$method ${path.substringBefore('?')}" to body)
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
        "GET /v1/messages/50/pickups" to buildJsonObject {
            put("received", JsonArray(listOf("审查助手", "发布助手", "文档整理", "构建监控", "测试助手", "设计评审", "服务巡检", "代码分析").mapIndexed { i, name ->
                buildJsonObject { put("channel", name); put("ref", if (i == 0) "b" else "member-$i") }
            }))
            put("complete", true)
        }.toString(),
        "GET /v1/messages/51/pickups" to """{"received":[{"channel":"构建助手","ref":"a"},{"channel":"审查助手","ref":"b"}],"complete":false}""",
        "PUT /v1/device" to """{"admin":true,"routes":["fcm"]}""",
        "GET /v1/messages" to """{"messages":[]}""", "POST /v1/ack" to "{}", "POST /v1/reply" to "{}",
        "GET /v1/keys" to """[{"id":"0123456789abcdef","name":"工作电脑","created":$now},{"id":"00000000legacy00","name":"默认","legacy":true},{"id":"0123456700000000","name":"旧手机","created":$now,"device":"${"9".repeat(16)}","device_removed":true}]""",
        "GET /v1/me/devices" to """[{"id":"${"a".repeat(16)}","created_at":$now},{"id":"${"d".repeat(16)}","created_at":0,"keys":2}]""",
        "GET /v1/admin/users" to """[{"id":"u1","name":"小林","devices":1,"codes":1},{"id":"u2","name":"小周","devices":2,"codes":0}]""",
        "GET /v1/admin/users/u1/codes" to """[{"id":"c1","code":"${"e".repeat(32)}","expires":${now + 3600}}]""",
        "GET /v1/admin/users/u1/devices" to """[{"id":"${"f".repeat(16)}","created_at":$now}]""",
        "GET /v1/admin/update" to """{"state":"available","current":"v0.1.4","latest":"v0.1.5","arch":"amd64"}"""
    )

    private inner class Ui(paired: Boolean = true, dark: Boolean? = null, val width: Int = 400, val height: Int = 860,
                           route: String? = null, initialMail: Mail = mail, setupComplete: Boolean = false) {
        val gateway = ScriptedGateway(answers)
        // Compose is not thread-safe, so everything runs between frames on the test thread, as on a device.
        private val work = java.util.concurrent.ConcurrentLinkedQueue<Runnable>()
        private val dispatcher = object : CoroutineDispatcher() {
            override fun dispatch(context: kotlin.coroutines.CoroutineContext, block: Runnable) { work.add(block) }
        }
        private fun runPending() { while (true) (work.poll() ?: return).run() }
        val inbox = Mailbox(MemoryDevice(account.takeIf { paired }, initialMail), gateway, dispatcher)
        private var clock = 0L
        val scene = ImageComposeScene(width * 2, height * 2, Density(2f), dispatcher).also {
            runBlocking { inbox.restore() }
            if (setupComplete) inbox.device.setPreference("setup", "yes")
            it.setContent {
                if (route == null) WingBell(inbox, when (dark) {
                    true -> darkColorScheme()
                    false -> lightColorScheme()
                    null -> null
                })
                else MaterialTheme(colorScheme = if (dark == true) darkColorScheme() else lightColorScheme()) {
                    Surface { SettingsPage(route, inbox, inbox.current, {}, {}, {}) }
                }
            }
        }
        private fun settle(frames: Int = 20): org.jetbrains.skia.Image {
            var image = scene.render(clock)
            repeat(frames) {
                image.close()
                java.lang.Thread.sleep(4)
                runPending()
                clock += 48_000_000
                image = scene.render(clock)
            }
            return image
        }
        fun shot(name: String, frames: Int = 20, sample: ((org.jetbrains.skia.Bitmap) -> Unit)? = null) {
            settle(frames).use { image ->
                System.getenv("WINGBELL_SCREENSHOTS")?.let { directory ->
                    File(directory).mkdirs()
                    image.encodeToData(EncodedImageFormat.PNG)!!.use { File(directory, "$name.png").writeBytes(it.bytes) }
                }
                if (sample != null) org.jetbrains.skia.Bitmap.makeFromImage(image).use(sample)
            }
        }
        fun pixels(name: String, frames: Int, xs: IntProgression, ys: IntProgression): List<Int> = buildList {
            shot(name, frames) { bitmap ->
                for (y in ys) for (x in xs) add(bitmap.getColor(x, y))
            }
        }
        fun tap(x: Int, y: Int, hold: Int = 1, after: Int = 20) {
            val at = Offset(x * 2f, y * 2f)
            scene.sendPointerEvent(PointerEventType.Press, at, timeMillis = clock / 1_000_000)
            settle(hold).close()
            // The long press timeout runs in real time.
            if (hold > 1) { java.lang.Thread.sleep(600); settle().close() }
            scene.sendPointerEvent(PointerEventType.Release, at, timeMillis = clock / 1_000_000)
            settle(after).close()
        }
        @OptIn(androidx.compose.ui.InternalComposeUiApi::class)
        fun type(text: String) {
            text.forEach { ch ->
                val event = AwtKeyEvent(java.awt.Canvas(), AwtKeyEvent.KEY_TYPED, 0L, 0, AwtKeyEvent.VK_UNDEFINED, ch)
                scene.sendKeyEvent(KeyEvent(Key.Unknown, KeyEventType.Unknown, ch.code, nativeEvent = event))
            }
        }
        fun close() { inbox.stop(); scene.close() }
    }

    @Test fun inboxAndSettings() {
        val ui = Ui()
        ui.shot("list")
        ui.tap(60, 100, hold = 2); ui.shot("list-selected")
        ui.close()
    }
    @Test fun storageShowsUsageAndPreservesPairingAfterClear() {
        val ui = Ui(route = "storage")
        try {
            AppLanguage.restore(ui.inbox.device, "zh-CN")
            ui.shot("storage")
            val inbox = ui.inbox
            val before = checkNotNull(inbox.current.account)
            runBlocking {
                assertEquals(mail.items.size, inbox.storage(before.id).messages)
                assertEquals(0, inbox.storage(before.id, clear = true).messages)
            }
            ui.shot("storage-cleared")
            assertEquals(before, inbox.current.account)
            assertEquals(mail.groups, inbox.current.mail.groups)
            assertEquals(mail.cursor, inbox.current.mail.cursor)
        } finally { ui.close(); AppLanguage.restore(MemoryDevice(null, Mail()), "en") }
    }
    @Test fun dark() { Ui(dark = true).run { shot("list-dark"); tap(200, 100); shot("thread-dark"); close() } }
    @Test fun pairing() {
        Ui(paired = false).run {
            try {
                shot("pair")
                assertNull(inbox.device.preference("language"))
                tap(268, 28)
                shot("languages")
                tap(28, 28)
                assertNull(inbox.device.preference("language"))
                assertNull(inbox.device.preference("setup"))
                tap(268, 28)
                tap(188, 267)
                assertEquals("zh-Hant", inbox.device.preference("language"))
                assertEquals("配對裝置", UiText.pair)
                shot("pair-hant")
                tap(268, 28)
                tap(188, 210)
                assertEquals("zh-Hans", inbox.device.preference("language"))
                assertEquals("配对设备", UiText.pair)
                shot("pair-hans")
            } finally {
                close()
                AppLanguage.restore(MemoryDevice(null, Mail()), "en")
            }
        }
    }
    @Test fun languagePageKeepsPairingDraftUntilSubmit() {
        Ui(paired = false).run {
            try {
                val code = "0123456789abcdef".repeat(2)
                tap(160, 500)
                type("https://push.example.com/")
                tap(160, 570)
                type(code)
                tap(268, 28)
                tap(188, 210)
                assertEquals("zh-Hans", inbox.device.preference("language"))
                assertNull(inbox.device.preference("setup"))
                assertTrue(gateway.calls.isEmpty())
                // A request can only reach the simulated gateway if both fields survived.
                tap(180, 650)
                val request = gateway.calls.single { it.first == "POST /v1/pair" }
                assertEquals(code, request.second?.str("code"))
            } finally {
                close()
                AppLanguage.restore(MemoryDevice(null, Mail()), "en")
            }
        }
    }

    @Test fun settingsCanRestoreSystemLanguage() {
        Ui(paired = false, dark = false, setupComplete = true).run {
            try {
                AppLanguage.restore(inbox.device, "zh-TW")
                tap(260, 818)
                shot("settings-hant")
                tap(180, 270)
                shot("settings-picker")
                tap(180, 153)
                assertEquals("en", inbox.device.preference("language"))
                assertEquals("Settings", UiText.settings)
                shot("settings-en")
                tap(180, 270)
                tap(180, 96)
                assertNull(AppLanguage.selection)
                assertEquals("設定", UiText.settings)
                shot("settings-system")
            } finally {
                close()
                AppLanguage.restore(MemoryDevice(null, Mail()), "en")
            }
        }
    }

    @Test fun languageSurvivesRestartAndDoesNotTranslateMessageContent() {
        val device = MemoryDevice(account, mail)
        try {
            AppLanguage.restore(device, "zh-CN")
            assertEquals("已连接", UiText.connected)
            AppLanguage.choose(device, AppLanguage.Traditional)
            AppLanguage.restore(device, "en-US")
            assertEquals("已連線", UiText.connected)
            assertEquals("預設對話", mail.threads().single { it.latest?.str("channel") == "general" }.name)
            val general = mail.items.single { it.str("channel") == "general" }
            assertTrue(general.matches(" 預設對話 ", null))
            assertTrue(general.matches("GENERAL", null))
            assertFalse(general.matches("預設對話", dayOf(general.num("created") - 172800)))
            assertEquals("[圖片] 预览", messagePreview("![预览](cid:image)"))
            assertEquals("已讀 1 · 未讀 2 · 待回覆 3", UiText.messageCounts(1, 2, 3))
            assertEquals("构建助手", mail.items.first().channel())
            AppLanguage.choose(device, null)
            assertEquals("Connected", UiText.connected)
            AppLanguage.restore(device, "zh-SG")
            assertEquals("已连接", UiText.connected)
            device.setPreference("language", "unknown")
            AppLanguage.restore(device, "fr-CA")
            assertEquals("Connected", UiText.connected)
        } finally {
            AppLanguage.restore(MemoryDevice(null, Mail()), "en")
        }
    }

    @Test fun thread() { Ui().run { tap(200, 100); shot("thread"); close() } }
    @Test fun jumpToLatestReturnsToTheSameMessage() {
        val history = Mail(items = (90 downTo 65).map { id ->
            message(id, "Build", "Build #$id", "Step $id completed.", ""","read":true""")
        }, cursor = 90)
        for (dark in listOf(false, true)) {
            val ui = Ui(dark = dark, initialMail = history)
            fun list(phase: String): List<Int> {
                // Keep the simulated mouse from highlighting different cards on each frame.
                ui.scene.sendPointerEvent(PointerEventType.Move, Offset(2f, 2f))
                return ui.pixels("jump-$dark-$phase", 28, 70..730 step 5, 250..1480 step 5)
            }
            try {
                ui.tap(180, 100)
                val latest = list("latest")
                ui.scene.sendPointerEvent(PointerEventType.Scroll, Offset(400f, 700f), scrollDelta = Offset(0f, -6f))
                assertTrue(latest != list("away"), "Scrolling should show older messages")
                ui.tap(200, 748)
                assertTrue(latest == list("returned"), "Jump should restore the latest message and hide the button")
            } finally {
                ui.close()
            }
        }
    }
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
    @Test fun groupPickupsOpenFromAgentStatus() {
        val broadcast = mail.copy(items = mail.items.map {
            if (it.num("id") == 50L) it.updated("peer_to", JsonPrimitive("")) else it
        })
        val ui = Ui(dark = true, initialMail = broadcast)
        try {
            AppLanguage.restore(ui.inbox.device, "zh-CN")
            ui.tap(200, 265)
            ui.shot("group-status")
            ui.tap(338, 586)
            ui.shot("group-pickups")
            assertEquals(1, ui.gateway.calls.count { it.first == "GET /v1/messages/50/pickups" })
            val before = ui.pixels("group-list", 5, 290..712 step 8, 640..1100 step 8)
            ui.scene.sendPointerEvent(PointerEventType.Scroll, Offset(510f, 850f), scrollDelta = Offset(0f, 6f))
            val after = ui.pixels("group-scrolled", 20, 290..712 step 8, 640..1100 step 8)
            assertNotEquals(before, after, "The receipt list should scroll inside the popup")
        } finally { ui.close(); AppLanguage.restore(MemoryDevice(null, Mail()), "en") }
    }

    @Test fun groupPickupsOpenFromUserStatus() {
        val post = message(51, "构建与审查", "我", "请确认构建结果", ""","peer_thread":"g","from_user":true,"read":true""")
        val ui = Ui(dark = false, initialMail = mail.copy(items = listOf(post)))
        try {
            AppLanguage.restore(ui.inbox.device, "zh-CN")
            ui.tap(200, 100)
            ui.shot("post-status")
            ui.tap(273, 717)
            ui.shot("post-pickups")
            assertEquals(1, ui.gateway.calls.count { it.first == "GET /v1/messages/51/pickups" })
        } finally { ui.close(); AppLanguage.restore(MemoryDevice(null, Mail()), "en") }
    }
    @Test fun selectMessage() { Ui().run { tap(200, 100); tap(200, 450, hold = 2); shot("message-selected"); close() } }
    // Compare only the center of the toolbar, outside the button ripple and blinking caret.
    private fun Ui.toolbar(name: String, frames: Int = 20, left: Boolean = false): List<Int> {
        val center = when {
            left -> (width * .35f).toInt()
            width > height -> (width * 1.35f).toInt()
            else -> width
        }
        return pixels(name, frames, center - 100 until center + 100 step 4, 20 until 100 step 4)
    }

    @Test fun search() {
        for ((tab, name) in listOf("search", "pending-search", "settings-search").withIndex()) {
            val ui = Ui(dark = tab == 1)
            try {
                if (tab != 0) ui.tap(if (tab == 1) 165 else 260, 818)
                val before = ui.toolbar("$name-before")
                ui.tap(357, 818, after = 0)
                val entering = ui.toolbar("$name-enter", 3)
                val open = ui.toolbar(name)
                assertEquals(3, setOf(before, entering, open).size, "Missing $name entrance")
                ui.tap(32, 30, after = 0)
                val leaving = ui.toolbar("$name-exit", 3)
                val closed = ui.toolbar("$name-closed")
                assertEquals(3, setOf(open, leaving, closed).size, "Missing $name exit")
                assertTrue(before == closed, "The original $name toolbar should return")
            } finally {
                ui.close()
            }
        }
    }
    @Test fun pendingSearchAnimatesEmptyStateAndFilteredResults() {
        for (empty in listOf(true, false)) {
            val ui = Ui(dark = !empty, initialMail = if (empty) Mail() else mail)
            val name = if (empty) "pending-empty" else "pending-filter"
            // Sample only the content. The animated toolbar and dock must not affect this assertion.
            fun body(phase: String, frames: Int = 20) =
                ui.pixels("$name-$phase", frames, 100 until 700 step 6, 200 until 1040 step 6)
            try {
                ui.tap(165, 818)
                val before = body("before")
                ui.tap(357, 818, after = if (empty) 0 else 20)
                if (!empty) ui.type("z")
                val entering = body("enter", 3)
                val noMatch = body("no-match")
                assertEquals(3, setOf(before, entering, noMatch).size, "Missing $name transition to no matches")
                ui.tap(32, 30, after = 0)
                val leaving = body("exit", 3)
                val closed = body("closed")
                assertEquals(3, setOf(noMatch, leaving, closed).size, "Missing $name transition back")
                assertTrue(before == closed, "Closing search should restore $name")
            } finally {
                ui.close()
            }
        }
    }

    @Test fun switchingSearchIgnoresLateCloseFromPreviousPane() {
        val state = SearchState()
        for (previous in SearchTarget.entries) {
            for (next in SearchTarget.entries.filterNot { it == previous }) {
                state.open(previous)
                state.open(next)
                state.close(previous)
                assertEquals(next, state.active)
                state.close(next)
                assertNull(state.active)
            }
        }
    }

    @Test fun settingsSearchFiltersAndClearsWithoutSearchingMessages() {
        val ui = Ui()
        fun rows(name: String) = ui.pixels("settings-filter-$name", 20, 32 until 740 step 5, 160 until 940 step 5)
        try {
            AppLanguage.restore(ui.inbox.device, "en")
            ui.tap(260, 818)
            ui.tap(357, 818)
            val before = rows("before")
            ui.type("mcp")
            val keys = rows("keys")
            ui.type("zzz")
            val empty = rows("empty")
            assertEquals(3, setOf(before, keys, empty).size, "Expected full settings, matching row and empty state")
            ui.tap(360, 30)
            assertEquals(before, rows("cleared"))
            ui.type("MCP")
            assertEquals(keys, rows("case"))
            ui.tap(158, 130)
            assertTrue(ui.gateway.calls.any { it.first == "GET /v1/keys" }, "Filtered key settings must be actionable")
        } finally {
            ui.close()
        }
    }

    @Test fun splitSearchFollowsActiveTabFromOneDock() {
        val ui = Ui(width = 1100, height = 760, dark = true)
        try {
            val chats = ui.toolbar("split-chats", left = true)
            ui.tap(342, 717)
            assertTrue(chats != ui.toolbar("split-search", left = true))
            ui.tap(32, 30)
            assertTrue(chats == ui.toolbar("split-chats-closed", left = true))
            for ((tab, x) in listOf("pending" to 140, "settings" to 245)) {
                ui.tap(x, 717)
                val before = ui.toolbar("split-$tab")
                ui.tap(1064, 30)
                assertTrue(before == ui.toolbar("split-$tab-corner"), "No second search button on $tab")
                ui.tap(342, 717)
                assertTrue(before != ui.toolbar("split-$tab-search"), "Search should open in $tab")
                assertTrue(chats == ui.toolbar("split-$tab-left", left = true), "Chat list should stay put")
                ui.tap(417, 30)
                assertTrue(before == ui.toolbar("split-$tab-closed"))
            }
        } finally {
            ui.close()
        }
    }

    @Test fun tabs() { Ui().run { tap(165, 818); shot("pending"); tap(260, 818); shot("settings"); close() } }
    @Test fun wideSettings() { Ui(width = 1100, height = 1300).run { tap(247, 1258); shot("wide-settings"); close() } }
    @Test fun management() {
        for (route in listOf("about", "keys", "devices", "users", "update", "licenses", "history/" + "c".repeat(16))) Ui(route = route).run {
            try {
                shot("page-" + route.substringBefore('/'))
                if (route == "users") {
                    tap(200, 160)
                    shot("page-user")
                    assertTrue(gateway.calls.any { it.first == "GET /v1/admin/users/u1/devices" })
                }
            } finally {
                close()
            }
        }
    }
    @Test fun settingsPagesGroupRowsOnOneThemedSurface() {
        for (dark in listOf(false, true)) {
            val theme = if (dark) "dark" else "light"
            val scheme = if (dark) darkColorScheme() else lightColorScheme()
            val background = (if (dark) scheme.surface else scheme.surfaceContainerLow).toArgb()
            val surface = (if (dark) scheme.surfaceContainerHigh else scheme.surfaceContainerLowest).toArgb()
            for (route in listOf("language", "devices", "users", "keys", "update")) {
                val ui = Ui(route = route, dark = dark)
                try {
                    AppLanguage.restore(ui.inbox.device, "zh-CN")
                    ui.shot("$route-$theme") { bitmap ->
                        assertEquals(background, bitmap.getColor(10, 200), "Wrong $route background in $theme mode")
                        // Sample the side margins outside the inset dividers and row content.
                        val band = (136..960).filter { y ->
                            bitmap.getColor(56, y) == surface && bitmap.getColor(744, y) == surface
                        }
                        assertTrue(band.isNotEmpty(), "Missing $route card in $theme mode")
                        assertEquals(band.last() - band.first() + 1, band.size, "Gap in $route group in $theme mode")
                    }
                } finally {
                    ui.close()
                    AppLanguage.restore(MemoryDevice(null, Mail()), "en")
                }
            }
        }
    }
    @Test fun removeDeviceDialog() {
        val ui = Ui(route = "devices")
        try {
            ui.shot("device-list")
            ui.tap(350, 219); ui.shot("device-menu")
            ui.tap(320, 323); ui.shot("device-remove")
        } finally {
            ui.close()
        }
    }
    @Test fun scanner() {
        for (state in CameraState.entries) {
            val scene = ImageComposeScene(800, 1720, Density(2f)) {
                ScannerOverlay(state, "未识别到有效的羽铃配对码", state == CameraState.Unavailable, {}, {}, {})
            }
            try {
                scene.render(0).use { image ->
                    System.getenv("WINGBELL_SCREENSHOTS")?.let { directory ->
                        File(directory).mkdirs()
                        image.encodeToData(EncodedImageFormat.PNG)!!.use { File(directory, "scanner-$state.png").writeBytes(it.bytes) }
                    }
                }
            } finally {
                scene.close()
            }
        }
    }
}
