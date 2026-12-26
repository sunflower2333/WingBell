@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
package life.kancy.wingbell

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
import io.ktor.http.Url
import io.ktor.http.encodeURLPathPart
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign

internal fun String.segment()=encodeURLPathPart()
@Composable
private fun SettingsGroup(label: String, content: @Composable ColumnScope.() -> Unit) {
    Text(label, Modifier.padding(start = 16.dp, bottom = 8.dp), color = palette.primary,
        style = MaterialTheme.typography.labelLarge)
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(22.dp)).background(cardColor)) { content() }
    Spacer(Modifier.height(20.dp))
}

@Composable
private fun Setting(
    icon: ImageVector, label: String, detail: String = "", divider: Boolean = false,
    arrow: ImageVector? = Glyph.ChevronRight, selectable: Boolean = false, extra: (@Composable () -> Unit)? = null, action: (() -> Unit)? = null
) {
    if (divider) HorizontalDivider(Modifier.padding(start = 56.dp, end = 16.dp), color = palette.outlineVariant.copy(alpha = .5f))
    Row(Modifier.fillMaxWidth().then(if (action == null) Modifier else Modifier.clickable(onClick = action))
        .heightIn(min = if (detail.isBlank()) 56.dp else 72.dp).padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
        Icon(icon, null, Modifier.size(24.dp), tint = palette.onSurfaceVariant)
        Column(Modifier.weight(1f)) {
            Text(label, style = MaterialTheme.typography.bodyLarge)
            if (detail.isNotBlank()) {
                val text = @Composable { Text(detail, color = palette.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium) }
                if (selectable) SelectionContainer(content = text) else text()
            }
        }
        if (extra != null) extra()
        if (arrow != null && action != null) Icon(arrow, null, Modifier.size(22.dp), tint = palette.onSurfaceVariant)
    }
}

@Composable
internal fun SettingsList(inbox: Mailbox, s: Snapshot, go: (String) -> Unit, alert: (String) -> Unit) {
    val scope = rememberCoroutineScope()
    val device = inbox.device
    var confirm by remember { mutableStateOf(false) }
    var localOnly by remember { mutableStateOf(false) }
    Box(Modifier.fillMaxSize().background(pageColor)) {
        GlassPage("设置") { top ->
            Column(Modifier.align(Alignment.TopCenter).widthIn(max = 720.dp).fillMaxSize()
                .verticalScroll(rememberScrollState()).navigationBarsPadding()
                .padding(start = 16.dp, end = 16.dp, top = top + 12.dp, bottom = if (LocalSplit.current) 28.dp else 108.dp)) {
                SettingsGroup("设备配对") {
                    Setting(Glyph.LinkRounded, if (s.account?.paired == true) "重新配对" else "配对设备",
                        if (s.account?.paired == true) "保留本机记录并更换连接" else "扫描二维码或输入服务器地址和配对码") { go("pair") }
                    if (s.account?.paired == true) Setting(Glyph.LinkOff, "解除配对", divider = true, arrow = null) { confirm = true }
                }
                if (s.linked) {
                    SettingsGroup("账号与访问") {
                        Setting(Glyph.DevicesOutlined, "我的设备", "查看已配对设备，移除旧设备") { go("devices") }
                        if (s.admin) Setting(Glyph.ManageAccountsOutlined, "用户管理", "管理用户、设备和配对码", true) { go("users") }
                        Setting(Glyph.KeyRounded, "MCP 密钥管理", "创建和撤销我的密钥", true) { go("keys") }
                    }
                }
                if (s.account?.paired == true) {
                    SettingsGroup("消息与通知") {
                        Setting(Glyph.NotificationsOutlined, if (device.notificationsAllowed()) "系统通知已允许" else "系统通知未授权", s.routes.joinToString(" → ") { it.uppercase() }.ifBlank {
                            if (device.platform == "android") "通过羽铃后台服务接收消息" else "暂无可用系统推送通道，打开应用时可同步"
                        }, arrow = null) { device.settings("details") }
                        if (device.platform == "android") {
                            Setting(Glyph.TrackChangesOutlined, "实时更新设置", divider = true, arrow = null) { device.settings("live") }
                            Setting(Glyph.QuickreplyOutlined, "横幅与快捷回复设置", divider = true, arrow = null) { device.settings("replies") }
                        }
                        fun togglePrivacy(value: Boolean) {
                            scope.launch {
                                try { inbox.configure(value) } catch (e: Exception) { alert(failureMessage(e)) }
                            }
                        }
                        Setting(Glyph.VisibilityOffOutlined, "隐藏通知正文", "只在收件箱显示消息内容", true, arrow = null,
                            extra = { Switch(s.mail.private, ::togglePrivacy) }) { togglePrivacy(!s.mail.private) }
                        Setting(Glyph.Sync, "重新检测推送通道", divider = true, arrow = null) { device.enablePush() }
                        if (device.platform == "android") Setting(Glyph.BatterySaverOutlined, "忽略电池优化",
                            "在系统设置中允许羽铃在后台接收消息", true, Glyph.OpenInNewRounded) { device.settings("battery") }
                    }
                    SettingsGroup("服务器") {
                        if (s.admin) Setting(Glyph.SystemUpdateAltRounded, "后端更新", "检查并安装最新正式版") { go("update") }
                        Setting(Glyph.DnsOutlined, s.account?.url.orEmpty(), s.account?.id.orEmpty(), s.admin, selectable = true)
                        Setting(Glyph.HubOutlined, if (s.online) "实时连接正常" else "实时连接已断开", if (s.revoked) "设备权限已撤销" else "WebSocket · HTTPS", true)
                    }
                }
                val archives = s.account?.archives.orEmpty()
                if (archives.isNotEmpty()) SettingsGroup("本机历史") {
                    archives.forEachIndexed { index, record ->
                        val id = record.str("id")
                        Setting(Glyph.HistoryRounded, runCatching { Url(record.str("url")).host }.getOrDefault(record.str("url")),
                            id, index > 0, arrow = null) { go("history/$id") }
                    }
                }
                SettingsGroup("应用") {
                    Setting(Glyph.InfoOutlineRounded, "关于", extra = {
                        inbox.releases.available?.let { Badge(containerColor = palette.primary, contentColor = palette.onPrimary) { Text("有新版本", Modifier.padding(horizontal = 5.dp, vertical = 3.dp)) } }
                    }) { go("about") }
                }
            }
        }
    }
    if (confirm) Confirm("解除配对？", "将停止接收新消息。已保存在本机的消息仍可查看、搜索和删除。", "解除配对", { confirm = false }) {
        confirm = false
        scope.launch {
            try { inbox.unlink() } catch (e: Exception) {
                if (e is CancellationException) throw e
                localOnly = true
            }
        }
    }
    if (localOnly) Confirm("无法联系服务器", "仅在本机解除会保留历史消息。服务器上的设备凭据可能仍然有效。", "仅在本机解除", { localOnly = false }) {
        localOnly = false
        scope.launch {
            try { inbox.unlink(localOnly = true) } catch (e: Exception) {
                if (e is CancellationException) throw e
                alert("保存失败，请稍后重试")
            }
        }
    }
}

@Composable
internal fun Confirm(
    title: String, message: String, action: String, close: () -> Unit, destructive: Boolean = false,
    extra: (@Composable () -> Unit)? = null, yes: () -> Unit
) {
    AlertDialog(close, title = { Text(title) }, text = { Column { Text(message); extra?.invoke() } },
        confirmButton = {
            Button(yes, colors = if (destructive) ButtonDefaults.buttonColors(palette.error, palette.onError) else ButtonDefaults.buttonColors()) {
                Text(action)
            }
        },
        dismissButton = { TextButton(close) { Text("取消") } })
}

/** Shared frame for secondary pages: header, centered column and system insets. */
@Composable
internal fun Page(
    title: String, back: (() -> Unit)?, refresh: (() -> Unit)? = null,
    maxWidth: Dp = 680.dp, scroll: ScrollState = rememberScrollState(), content: @Composable ColumnScope.() -> Unit
) {
    Column(Modifier.fillMaxSize().background(palette.surface)) {
        PageBar(title, back, refresh?.let { { IconButton(it) { Icon(Icons.Default.Refresh, "刷新") } } })
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
            Column(Modifier.widthIn(max = maxWidth).fillMaxSize().verticalScroll(scroll).navigationBarsPadding()
                .padding(start = 18.dp, end = 18.dp, top = 12.dp, bottom = 32.dp), content = content)
        }
    }
}

@Composable
internal fun SettingsPage(route: String, inbox: Mailbox, s: Snapshot, go: (String) -> Unit, back: () -> Unit, alert: (String) -> Unit) {
    when {
        route == "pair" -> PairForm(inbox, s, back)
        route == "about" -> About(inbox, go, back, alert)
        route == "licenses" -> Licenses(back)
        route.startsWith("history/") -> {
            var archive by remember(route) { mutableStateOf<Mailbox?>(null) }
            LaunchedEffect(route) {
                try {
                    archive = inbox.archive(s.account?.archives.orEmpty().first { it.str("id") == route.substringAfter('/') })
                } catch (e: Exception) {
                    if (e is CancellationException) throw e
                    alert("无法读取本机历史")
                    back()
                }
            }
            archive?.let { box ->
                val saved by box.updates.collectAsState()
                Home(box, saved, back)
            }
        }
        route == "keys" -> KeyManager(inbox, s, back, alert)
        route == "devices" -> MyDevices(inbox, s, back, alert)
        route == "users" -> UserManager(inbox, s, back, alert)
        route == "update" -> ServerUpdate(inbox, back)
    }
}

@Composable
private fun About(inbox: Mailbox, go: (String) -> Unit, back: () -> Unit, alert: (String) -> Unit) {
    val device = inbox.device
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()
    val updates = inbox.releases
    @Composable fun entry(
        icon: ImageVector, label: String, detail: String = "", trailing: @Composable () -> Unit, hold: (() -> Unit)? = null, action: () -> Unit
    ) = Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).combinedClickable(onLongClick = hold, onClick = action)
            .heightIn(min = 56.dp).padding(horizontal = 8.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Icon(icon, null, tint = palette.onSurfaceVariant)
        Column(Modifier.weight(1f)) {
            Text(label, style = MaterialTheme.typography.bodyLarge)
            if (detail.isNotEmpty()) Text(detail, style = MaterialTheme.typography.bodyMedium, color = palette.onSurfaceVariant)
        }
        trailing()
    }
    @Composable fun small(icon: ImageVector) = Icon(icon, null, Modifier.size(20.dp), tint = palette.onSurfaceVariant)
    @Composable fun rule() = HorizontalDivider(Modifier.padding(start = 48.dp, end = 8.dp), color = palette.outlineVariant)
    Page("关于", back, maxWidth = 540.dp) {
        BellLogo(116.dp, Modifier.align(Alignment.CenterHorizontally))
        Text("羽铃", Modifier.align(Alignment.CenterHorizontally).padding(top = 10.dp, bottom = 6.dp),
            style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
        Text(device.version, Modifier.align(Alignment.CenterHorizontally),
            style = MaterialTheme.typography.bodyMedium, color = palette.onSurfaceVariant)
        Text("羽铃是一款自托管的消息收件箱。你可以按会话查看 AI 助手发来的进度和提醒，直接回复提问。",
            Modifier.padding(start = 8.dp, end = 8.dp, top = 24.dp, bottom = 28.dp), textAlign = TextAlign.Center,
            style = MaterialTheme.typography.bodyMedium, lineHeight = 22.sp, color = palette.onSurfaceVariant)
        val latest = updates.available
        entry(
            if (latest != null) Glyph.DownloadRounded else Glyph.SystemUpdateAltRounded,
            when { updates.checking -> "正在检查更新…"; latest != null -> "下载更新"; else -> "检查更新" },
            when {
                latest != null -> "当前 ${device.version.substringBefore('-')} · 最新 $latest"
                updates.checking -> ""
                updates.failed -> "检查失败，点按重试"
                updates.checked -> "已是最新版本"
                else -> ""
            },
            { if (updates.checking) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp) else small(if (latest != null) Glyph.OpenInNewRounded else Icons.Default.Refresh) }
        ) {
            if (updates.checking) return@entry
            if (latest != null) { if (!updates.openRelease()) alert("无法打开浏览器，请从项目地址查看发布版本") } else scope.launch { updates.check(manual = true) }
        }
        rule()
        entry(Glyph.CodeRounded, "项目地址", trailing = { small(Glyph.OpenInNewRounded) },
            hold = { clipboard.setText(AnnotatedString(PROJECT)); alert("链接已复制") }) { if (!device.open(PROJECT)) alert("无法打开浏览器，请长按复制链接") }
        rule()
        entry(Glyph.DescriptionOutlined, "开源许可", trailing = { small(Glyph.ChevronRight) }) { go("licenses") }
        Text("Powered by Kotlin & Miuix", Modifier.align(Alignment.CenterHorizontally).padding(top = 40.dp),
            style = MaterialTheme.typography.bodySmall, color = palette.onSurfaceVariant)
    }
}

@Composable
private fun Licenses(back: () -> Unit) {
    var opened by remember { mutableStateOf<Pair<String, String>?>(null) }
    BackHandler(opened != null) { opened = null }
    val entry = opened
    if (entry != null) Page(entry.first, { opened = null }, maxWidth = 760.dp) {
        // License files are wrapped for terminals; rejoin the lines of each paragraph.
        val text = remember(entry) {
            entry.second.split(Regex("\n\\s*\n")).joinToString("\n\n") { it.trim().replace(Regex("\\s*\n\\s*"), " ") }
        }
        SelectionContainer { Text(text, style = MaterialTheme.typography.bodyMedium) }
    } else Page("开源许可", back) {
        licenses.forEach { item ->
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).clickable { opened = item }
                .heightIn(min = 56.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(item.first, Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
                Icon(Glyph.ChevronRight, null, Modifier.size(24.dp), tint = palette.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun PairForm(inbox: Mailbox, s: Snapshot, back: () -> Unit) {
    var url by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var error by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var replacing by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val firstRun = remember { s.account == null && inbox.device.preference("setup") == null }
    BackHandler(busy) {}
    fun valid() = pairingCode.matches(code.trim()) && runCatching { pairingBase(url) }.isSuccess
    fun submit() {
        busy = true
        error = ""
        scope.launch {
            try {
                inbox.pair(url, code)
                back()
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                val status = (e as? ApiError)?.status ?: 0
                error = when {
                    status == 403 -> "配对码无效或已过期"
                    status == 429 -> "请求过于频繁，请稍后重试"
                    status >= 500 -> "服务器或临时通道不可用（$status）"
                    else -> "无法配对，请检查网络和服务器地址"
                }
            } finally {
                busy = false
            }
        }
    }
    if (replacing) Confirm("重新配对？", "新配对成功后将解除本机原有配对，历史消息会保留。", "继续配对", { replacing = false }) {
        replacing = false
        submit()
    }
    fun scan() = inbox.device.scan { result ->
        if (result == null) return@scan
        val invite = pairingInvite(result)
        if (invite == null) error = "未识别到有效的羽铃配对码"
        else {
            url = invite.url
            code = invite.code
            error = ""
        }
    }
    val fields = TextFieldDefaults.colors(
        focusedContainerColor = palette.surfaceContainerLow, unfocusedContainerColor = palette.surfaceContainerLow,
        focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent
    )
    Column(Modifier.fillMaxSize().background(palette.surface)) {
        PageBar(if (firstRun) "配对设备" else "连接服务器", if (firstRun) null else ({ if (!busy) back() }),
            if (firstRun) ({ TextButton(back, Modifier.padding(end = 8.dp), enabled = !busy) { Text("跳过") } }) else null)
        Box(Modifier.fillMaxSize().navigationBarsPadding(), contentAlignment = Alignment.Center) {
            Column(Modifier.verticalScroll(rememberScrollState()).padding(24.dp).widthIn(max = 440.dp).fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally) {
                BellLogo(88.dp)
                Text("羽铃", Modifier.padding(top = 8.dp, bottom = 24.dp), style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold)
                OutlinedButton(::scan, Modifier.fillMaxWidth().height(52.dp), enabled = !busy) {
                    Icon(Glyph.QrCodeScanner, null)
                    Spacer(Modifier.width(8.dp))
                    Text("扫描配对二维码")
                }
                Row(Modifier.padding(vertical = 18.dp), verticalAlignment = Alignment.CenterVertically) {
                    HorizontalDivider(Modifier.weight(1f))
                    Text("或手动填写", Modifier.padding(horizontal = 14.dp))
                    HorizontalDivider(Modifier.weight(1f))
                }
                TextField(url, { url = it }, Modifier.fillMaxWidth(), singleLine = true, shape = RoundedCornerShape(16.dp), colors = fields,
                    leadingIcon = { Icon(Glyph.DnsOutlined, null) }, label = { Text("服务器地址") }, placeholder = { Text("https://push.example.com") },
                    keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri))
                Spacer(Modifier.height(12.dp))
                TextField(code, { code = it }, Modifier.fillMaxWidth(), singleLine = true, shape = RoundedCornerShape(16.dp), colors = fields,
                    leadingIcon = { Icon(Glyph.KeyRounded, null) }, label = { Text("配对码") },
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Password))
                if (error.isNotEmpty()) Text(error, Modifier.fillMaxWidth().padding(top = 12.dp), color = palette.error)
                Button({
                    when {
                        !valid() -> error = "请检查 HTTPS 地址和配对码"
                        inbox.current.account?.paired == true -> replacing = true
                        else -> submit()
                    }
                }, Modifier.padding(top = 20.dp).fillMaxWidth().height(54.dp), enabled = !busy) {
                    Text(if (busy) "正在配对…" else "确认配对")
                }
                Text("请先核对服务器地址。配对成功后自动识别权限。", Modifier.padding(top = 6.dp),
                    style = MaterialTheme.typography.bodySmall, color = palette.onSurfaceVariant)
            }
        }
    }
}
