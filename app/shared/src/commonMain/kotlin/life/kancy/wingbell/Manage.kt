package life.kancy.wingbell

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
import kotlin.time.Duration.Companion.minutes
import kotlin.time.TimeSource

private suspend fun Mailbox.list(path: String) = call("GET", path).jsonArray.map { it.jsonObject }

@Composable
private fun Card(onClick: (() -> Unit)? = null, content: @Composable RowScope.() -> Unit) {
    Row(
        Modifier.padding(bottom = 10.dp).fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(palette.surfaceContainerHighest)
            .then(if (onClick == null) Modifier else Modifier.clickable(onClick = onClick))
            .padding(start = 16.dp, end = 8.dp, top = 10.dp, bottom = 10.dp),
        verticalAlignment = Alignment.CenterVertically, content = content
    )
}

@Composable
private fun WideButton(icon: ImageVector, label: String, enabled: Boolean, action: () -> Unit) {
    Button(action, Modifier.fillMaxWidth().height(50.dp), enabled = enabled) {
        Icon(icon, null, Modifier.size(20.dp))
        Spacer(Modifier.width(8.dp))
        Text(label)
    }
}

@Composable
private fun Notice(text: String) =
    Text(text, Modifier.fillMaxWidth().padding(vertical = 40.dp), textAlign = TextAlign.Center)

@Composable
private fun Failure(text: String?) {
    if (text != null) Text(text, Modifier.padding(vertical = 6.dp), color = palette.error)
}

@Composable
private fun NameDialog(
    title: String, label: String, hint: String, limit: Int, action: String,
    initial: String = "", optional: Boolean = false, close: () -> Unit, done: (String) -> Unit
) {
    var name by remember { mutableStateOf(initial) }
    AlertDialog(close, title = { Text(title) }, text = {
        OutlinedTextField(name, { name = it.take(limit) }, Modifier.fillMaxWidth(), singleLine = true, label = { Text(label) },
            placeholder = { if (!optional) Text(hint) }, supportingText = { Text(if (optional) hint else "${name.length}/$limit") })
    }, confirmButton = { Button({ done(name.trim()) }, enabled = optional || name.isNotBlank()) { Text(action) } },
        dismissButton = { TextButton(close) { Text("取消") } })
}

@Composable
internal fun KeyManager(inbox: Mailbox, s: Snapshot, back: () -> Unit, alert: (String) -> Unit) {
    val scope = rememberCoroutineScope()
    val clipboard = LocalClipboardManager.current
    var keys by remember { mutableStateOf<List<Row>?>(null) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var creating by remember { mutableStateOf(false) }
    var secret by remember { mutableStateOf<String?>(null) }
    var revoking by remember { mutableStateOf<Row?>(null) }
    suspend fun load() {
        busy = true
        error = null
        try { keys = inbox.list("/v1/keys") }
        catch (e: Exception) {
            if (e is CancellationException) throw e
            error = "无法读取密钥，请检查连接。"
        } finally { busy = false }
    }
    LaunchedEffect(Unit) { load() }
    Page("MCP 密钥管理", back, refresh = if (s.linked) ({ if (!busy) scope.launch { load() } }) else null) {
        if (!s.linked) return@Page Notice("设备配对已失效。")
        Text("密钥仅属于当前用户，可用于 MCP 和 HTTP 接口。请为每个客户端单独创建。",
            style = MaterialTheme.typography.bodyMedium, lineHeight = 21.sp, color = palette.onSurfaceVariant)
        Spacer(Modifier.height(20.dp))
        WideButton(Icons.Default.Add, "创建密钥", !busy) { creating = true }
        Spacer(Modifier.height(24.dp))
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth().padding(bottom = 10.dp))
        Failure(error)
        if (keys?.isEmpty() == true) Notice("暂无可用密钥")
        keys.orEmpty().forEach { key ->
            Card {
                Icon(Glyph.KeyRounded, null, tint = palette.primary)
                Column(Modifier.weight(1f).padding(start = 16.dp)) {
                    Text(key.str("name"), maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyLarge)
                    Text((if (key.yes("legacy")) "环境变量" else dateTime(key.num("created"))) + " · " + key.str("id").takeLast(8),
                        style = MaterialTheme.typography.bodyMedium, color = palette.onSurfaceVariant)
                    if (key.yes("device_removed")) Text("创建此密钥的设备已移除",
                        style = MaterialTheme.typography.bodyMedium, color = palette.error)
                }
                TextButton({ revoking = key }, enabled = !busy) { Text("撤销", color = palette.error) }
            }
        }
    }
    if (creating) NameDialog("创建 MCP 密钥", "密钥名称", "例如，工作电脑", 64, "创建", close = { creating = false }) { name ->
        creating = false
        scope.launch {
            busy = true
            try {
                secret = inbox.call("POST", "/v1/keys", buildJsonObject { put("name", name) }).jsonObject.str("key")
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                alert(if (e is ApiError && e.status == 409) "密钥数量已达上限，请先撤销不再使用的密钥。" else "未能获取密钥，请先检查列表再重试。")
            }
            load()
        }
    }
    secret?.let { value ->
        // Shown once, so only an explicit choice may dismiss it.
        AlertDialog({}, title = { Text("密钥已创建") }, text = {
            Column {
                Text("仅显示这一次。请复制到对应客户端并妥善保存。")
                Spacer(Modifier.height(16.dp))
                SelectionContainer { Text(value, fontFamily = FontFamily.Monospace) }
            }
        }, confirmButton = {
            Button({ clipboard.setText(AnnotatedString(value)); secret = null; alert("已复制密钥") }) { Text("复制密钥") }
        }, dismissButton = { TextButton({ secret = null }) { Text("关闭") } })
    }
    revoking?.let { key ->
        Confirm("撤销密钥？", "使用「${key.str("name")}」的客户端将立即失去访问权限。此操作无法撤销。", "确认撤销", { revoking = null }, true) {
            revoking = null
            scope.launch {
                busy = true
                try { inbox.call("DELETE", "/v1/keys/${key.str("id").segment()}") }
                catch (e: Exception) {
                    if (e is CancellationException) throw e
                    alert("未能确认撤销结果，请刷新列表。")
                }
                load()
            }
        }
    }
}

@Composable
internal fun MyDevices(inbox: Mailbox, s: Snapshot, back: () -> Unit, alert: (String) -> Unit) = Page("我的设备", back) {
    if (!s.linked) Notice("本机配对已失效。") else DevicePanel(inbox, null, 0, alert)
}

/** [version] reloads the list when the surrounding page learns about a change. */
@Composable
private fun DevicePanel(
    inbox: Mailbox, user: String?, version: Int, alert: (String) -> Unit,
    replace: (suspend (String) -> Unit)? = null, removed: (String) -> Unit = {}
) {
    val scope = rememberCoroutineScope()
    val owner = inbox.current.account?.id.orEmpty()
    val base = if (user == null) "/v1/me/devices" else "/v1/admin/users/${user.segment()}/devices"
    // Labels stay on this installation and are scoped to the pairing.
    val notesKey = "devices-$owner-${user ?: "me"}"
    var notes by remember {
        mutableStateOf(runCatching {
            Json.parseToJsonElement(inbox.device.preference(notesKey).orEmpty()).jsonObject.mapValues { it.value.jsonPrimitive.content }
        }.getOrDefault(emptyMap()))
    }
    var devices by remember { mutableStateOf<List<Row>?>(null) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var renaming by remember { mutableStateOf<String?>(null) }
    var replacing by remember { mutableStateOf<String?>(null) }
    var revoking by remember { mutableStateOf<String?>(null) }
    suspend fun load() {
        busy = true
        error = null
        try { devices = inbox.list(base) }
        catch (e: Exception) {
            if (e is CancellationException) throw e
            devices = null
            error = if (e is ApiError && e.status == 404) "设备列表不可用，请确认后端已更新。" else "无法加载设备，请刷新重试。"
        } finally { busy = false }
    }
    fun act(block: suspend () -> Unit) {
        if (busy) return
        scope.launch {
            busy = true
            try { block() }
            catch (e: Exception) {
                if (e is CancellationException) throw e
                alert("操作未完成，请刷新设备列表后重试。")
            } finally { busy = false }
        }
    }
    fun label(id: String) = notes[id]?.let { "$it（$id）" } ?: id
    LaunchedEffect(version) { load() }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("已配对设备" + (devices?.let { "（${it.size} 台）" } ?: ""), Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
        IconButton({ scope.launch { load() } }, enabled = !busy) { Icon(Icons.Default.Refresh, "刷新设备") }
    }
    if (busy && devices == null) LinearProgressIndicator(Modifier.fillMaxWidth())
    Failure(error)
    devices.orEmpty().forEach { device ->
        val id = device.str("id")
        val current = id == owner
        val created = device.num("created_at")
        Card {
            Column(Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(notes[id] ?: id, Modifier.weight(1f, false), fontFamily = if (id in notes) null else FontFamily.Monospace)
                    if (current) Text("本机", color = palette.primary, style = MaterialTheme.typography.labelLarge)
                }
                if (id in notes) Text(id, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodyMedium, color = palette.onSurfaceVariant)
                Text(if (created == 0L) "配对时间未知" else "配对于 ${dateTime(created)}",
                    style = MaterialTheme.typography.bodyMedium, color = palette.onSurfaceVariant)
            }
            Box {
                var menu by remember { mutableStateOf(false) }
                IconButton({ menu = true }, enabled = !busy) { Icon(Icons.Default.MoreVert, "管理设备 $id") }
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem({ Text("编辑备注") }, { menu = false; renaming = id })
                    if (!current && replace != null) DropdownMenuItem({ Text("替换设备") }, { menu = false; replacing = id })
                    if (!current) DropdownMenuItem({ Text("移除设备", color = palette.error) }, { menu = false; revoking = id })
                }
            }
        }
    }
    if (user == null && devices != null) Text("如需移除本机，请在设置中选择「解除配对」。", style = MaterialTheme.typography.bodySmall)

    renaming?.let { id ->
        NameDialog("设备备注", "备注名", "仅保存在本机，留空可清除。", 24, "保存", notes[id].orEmpty(), true, { renaming = null }) { name ->
            renaming = null
            notes = if (name.isEmpty()) notes - id else notes + (id to name)
            inbox.device.setPreference(notesKey, JsonObject(notes.mapValues { JsonPrimitive(it.value) }).toString())
        }
    }
    replacing?.let { id ->
        Confirm("替换设备？", "为 ${label(id)} 生成一次性替换码。新设备配对成功后，原设备才会失效。再次生成将作废之前的替换码。",
            "生成替换码", { replacing = null }) {
            replacing = null
            act { replace?.invoke(id) }
        }
    }
    revoking?.let { id ->
        val keys = devices?.firstOrNull { it.str("id") == id }?.num("keys") ?: 0
        var withKeys by remember(id) { mutableStateOf(false) }
        Confirm("移除设备？", "移除 ${label(id)} 后，该设备将无法继续收信，对应的替换码也会失效。已保存的本机消息不会被远程删除。",
            "确认移除", { revoking = null }, extra = if (keys == 0L) null else ({
                Spacer(Modifier.height(12.dp))
                Row(Modifier.fillMaxWidth().toggleable(withKeys, role = Role.Checkbox) { withKeys = it }.padding(vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(withKeys, null)
                    Text("同时撤销该设备创建的 $keys 个密钥。设备丢失或被盗时请勾选，否则这些密钥仍可使用。", Modifier.padding(start = 12.dp))
                }
            })) {
            revoking = null
            act {
                inbox.call("DELETE", "$base/${id.segment()}" + if (withKeys) "?revoke_keys=1" else "")
                devices = devices?.filterNot { it.str("id") == id }
                removed(id)
            }
        }
    }
}

@Composable
internal fun UserManager(inbox: Mailbox, s: Snapshot, back: () -> Unit, alert: (String) -> Unit) {
    val scope = rememberCoroutineScope()
    var users by remember { mutableStateOf<List<Row>?>(null) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var creating by remember { mutableStateOf(false) }
    var opened by remember { mutableStateOf<Row?>(null) }
    suspend fun load() {
        busy = true
        error = null
        try { users = inbox.list("/v1/admin/users") }
        catch (e: Exception) {
            if (e is CancellationException) throw e
            error = if (e is ApiError && e.status == 404) "请先将后端更新到支持用户管理的版本。" else "无法加载用户，请稍后重试。"
        } finally { busy = false }
    }
    LaunchedEffect(opened == null) { if (opened == null && s.admin) load() }
    opened?.let { user ->
        BackHandler(true) { opened = null }
        UserDetail(inbox, s, user, { opened = null }, alert)
        return
    }
    Page("用户管理", back, refresh = { if (!busy) scope.launch { load() } }) {
        if (!s.admin) return@Page Notice("管理员权限已失效。")
        WideButton(Icons.Default.Person, "创建用户", !busy) { creating = true }
        Spacer(Modifier.height(18.dp))
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth().padding(bottom = 10.dp))
        Failure(error)
        if (users?.isEmpty() == true) Notice("还没有用户。创建用户后，可为其添加配对码。")
        users.orEmpty().forEach { user ->
            Card({ if (!busy) opened = user }) {
                Box(Modifier.size(40.dp).background(palette.primaryContainer, CircleShape), contentAlignment = Alignment.Center) {
                    Icon(Icons.Default.Person, null, tint = palette.onPrimaryContainer)
                }
                Column(Modifier.weight(1f).padding(horizontal = 16.dp)) {
                    Text(user.str("name"), maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyLarge)
                    Text("${user.num("devices")} 台设备 · ${user.num("codes")} 个有效配对码",
                        style = MaterialTheme.typography.bodyMedium, color = palette.onSurfaceVariant)
                }
                Icon(Glyph.ChevronRight, null, Modifier.size(22.dp), tint = palette.onSurfaceVariant)
            }
        }
    }
    if (creating) NameDialog("创建用户", "用户名", "例如，小林", 64, "创建", close = { creating = false }) { name ->
        creating = false
        scope.launch {
            busy = true
            try {
                opened = inbox.call("POST", "/v1/admin/users", buildJsonObject { put("name", name) }).jsonObject
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                alert(if (e is ApiError && e.status == 409) "用户名已存在。" else "未能创建用户，请刷新后重试。")
            } finally { busy = false }
        }
    }
}

@Composable
private fun UserDetail(inbox: Mailbox, s: Snapshot, user: Row, back: () -> Unit, alert: (String) -> Unit) {
    val scope = rememberCoroutineScope()
    val scroll = rememberScrollState()
    val name = user.str("name")
    val base = "/v1/admin/users/${user.str("id").segment()}"
    var codes by remember { mutableStateOf<List<Row>?>(null) }
    var selected by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var version by remember { mutableIntStateOf(0) }
    var revoking by remember { mutableStateOf<String?>(null) }
    var deleting by remember { mutableStateOf(false) }
    val grant = codes?.firstOrNull { it.str("id") == selected } ?: codes?.firstOrNull()
    suspend fun load(silent: Boolean = false) {
        if (busy) return
        busy = true
        try {
            val next = inbox.list("$base/codes")
            // A consumed code means that a device has just paired.
            if (!silent || codes.orEmpty().any { old -> next.none { it.str("id") == old.str("id") } }) version++
            codes = next
            error = null
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            if (!silent || codes.orEmpty().any { it.num("expires") <= epoch() }) codes = null
            error = "无法确认配对码是否有效，请刷新。"
        } finally { busy = false }
    }
    suspend fun add(replaces: String? = null) {
        if (busy) return
        busy = true
        try {
            val path = if (replaces == null) "$base/codes" else "$base/devices/${replaces.segment()}/replacement-code"
            val code = inbox.call("POST", path).jsonObject
            codes = listOf(code) + codes.orEmpty().filter { replaces == null || it.str("replaces_device") != replaces }
            selected = code.str("id")
            error = null
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            error = "未能确认配对码，请刷新后重试。"
        } finally { busy = false }
        scroll.scrollTo(0)
    }
    LaunchedEffect(Unit) {
        load()
        while (true) {
            delay(10_000)
            if (codes?.isNotEmpty() == true) load(silent = true)
        }
    }
    Page(name, back, refresh = { scope.launch { load() } }, scroll = scroll) {
        if (!s.admin) return@Page Notice("管理员权限已失效。")
        if (codes == null && busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        Failure(error)
        val all = codes.orEmpty()
        if (all.size > 1) Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            all.forEachIndexed { index, code ->
                FilterChip(code == grant, { selected = code.str("id") }, {
                    Text((if (code.str("replaces_device").isEmpty()) "配对码" else "替换码") + " ${all.size - index}")
                })
            }
        }
        if (grant != null) {
            PairingCard(inbox, name, grant, alert)
            Text(if (grant.str("replaces_device").isEmpty()) "可截图发给该用户。请勿公开分享。" else "扫码配对后将移除原设备，设备总数不变。请勿公开分享。",
                Modifier.fillMaxWidth().padding(top = 12.dp), textAlign = TextAlign.Center)
        } else if (codes != null) Notice("暂无有效配对码。每台新设备需要一个配对码。")
        Spacer(Modifier.height(18.dp))
        WideButton(Glyph.QrCodeScanner, "添加配对码", !busy) { scope.launch { add() } }
        if (grant != null) TextButton({ revoking = grant.str("id") }, Modifier.align(Alignment.CenterHorizontally), enabled = !busy) { Text("撤销此配对码") }
        Spacer(Modifier.height(18.dp))
        DevicePanel(inbox, user.str("id"), version, alert, replace = { add(it) }) { device ->
            codes = codes?.filterNot { it.str("replaces_device") == device }
        }
        Spacer(Modifier.height(28.dp))
        TextButton({ deleting = true }, Modifier.align(Alignment.CenterHorizontally), enabled = !busy) { Text("删除用户", color = palette.error) }
    }
    fun remove(path: String, done: () -> Unit) {
        scope.launch {
            busy = true
            try {
                inbox.call("DELETE", path)
                error = null
                done()
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                error = "操作未完成，请刷新后重试。"
            } finally { busy = false }
        }
    }
    revoking?.let { id ->
        Confirm("撤销配对码？", "此二维码和配对码将立即失效，不影响已经配对的设备。", "确认撤销", { revoking = null }, true) {
            revoking = null
            remove("$base/codes/${id.segment()}") { codes = codes?.filterNot { it.str("id") == id } }
        }
    }
    if (deleting) Confirm("删除用户？", "删除「$name」后，该用户的设备、配对码和 MCP 密钥将全部失效，无法撤销。", "确认删除", { deleting = false }, true) {
        deleting = false
        remove(base, back)
    }
}

@Composable
private fun PairingCard(inbox: Mailbox, name: String, grant: Row, alert: (String) -> Unit) {
    val clipboard = LocalClipboardManager.current
    val site = inbox.current.account?.url.orEmpty()
    val code = grant.str("code")
    val image = remember(site, code) {
        inbox.device.qr(buildJsonObject { put("url", site); put("code", code) }.toString())?.let(::decodeImage)
    }
    val qr: @Composable () -> Unit = {
        Box(Modifier.size(248.dp).clip(RoundedCornerShape(14.dp)).background(Color.White).padding(8.dp)) {
            if (image != null) Image(image, "配对二维码", Modifier.fillMaxSize())
        }
    }
    val description: @Composable (Modifier) -> Unit = { modifier ->
        Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) {
            Text("羽铃 · $name", textAlign = TextAlign.Center, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
            grant.str("replaces_device").takeIf { it.isNotEmpty() }?.let { Text("替换设备 · $it", textAlign = TextAlign.Center) }
            Text(site, Modifier.padding(top = 8.dp, bottom = 14.dp), textAlign = TextAlign.Center, style = MaterialTheme.typography.bodyMedium)
            Text("仅限一次 · ${dateTime(grant.num("expires"))} 到期", textAlign = TextAlign.Center,
                style = MaterialTheme.typography.labelLarge, color = palette.primary)
            SelectionContainer(Modifier.padding(top = 12.dp, bottom = 6.dp)) {
                Text(code, textAlign = TextAlign.Center, fontFamily = FontFamily.Monospace, fontSize = 13.sp)
            }
            TextButton({ clipboard.setText(AnnotatedString(code)); alert("已复制配对码") }) { Text("复制配对码") }
        }
    }
    BoxWithConstraints(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(palette.surfaceContainerHighest).padding(18.dp)) {
        if (maxWidth >= 540.dp) Row(verticalAlignment = Alignment.CenterVertically) {
            qr()
            Spacer(Modifier.width(20.dp))
            description(Modifier.weight(1f))
        } else Column(horizontalAlignment = Alignment.CenterHorizontally) {
            qr()
            Spacer(Modifier.height(16.dp))
            description(Modifier.fillMaxWidth())
        }
    }
}

private class UpdateFailure(override val message: String) : Exception(message)

@Composable
internal fun ServerUpdate(inbox: Mailbox, back: () -> Unit) {
    val scope = rememberCoroutineScope()
    var info by remember { mutableStateOf(emptyRow) }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var updated by remember { mutableStateOf(false) }
    suspend fun poll(install: Boolean) {
        var target = if (install) info.str("latest") else null
        var first = true
        val started = TimeSource.Monotonic.markNow()
        while (started.elapsedNow() < 3.minutes) {
            try {
                info = if (first && install) inbox.call("POST", "/v1/admin/update?version=${target.orEmpty().segment()}").jsonObject
                    else inbox.call("GET", "/v1/admin/update" + if (first) "?check=1" else "").jsonObject
                when (val state = info.str("state")) {
                    "failed", "rolled_back", "unsupported" -> return
                    "downloading", "restarting" -> target = target ?: info.str("latest")
                    "checking" -> Unit
                    else -> {
                        if (target == null) return
                        if (info.str("current") == target) { updated = true; return }
                        if (state != "idle") return
                    }
                }
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                // A dropped response may mean the server already restarted.
                if (target == null || (e is ApiError && e.status !in listOf(502, 503, 504))) throw e
            }
            // Poll the status only; never submit the installation twice.
            first = false
            delay(2000)
        }
        throw UpdateFailure("暂时无法确认新版本，请稍后重新检查。")
    }
    fun run(install: Boolean = false) {
        if (busy) return
        busy = true
        error = null
        updated = false
        scope.launch {
            try { poll(install) }
            catch (e: Exception) {
                if (e is CancellationException) throw e
                error = when {
                    e is UpdateFailure -> e.message
                    e !is ApiError -> "无法连接服务器，请检查网络后重试。"
                    e.status == 401 || e.status == 403 -> "需要管理员设备权限。"
                    e.status == 404 -> "此后端还不支持在线更新，请先手动安装支持更新的版本。"
                    e.status == 409 -> "版本或安装状态已变化，请重新检查。"
                    else -> "无法获取发布信息，请稍后重试。"
                }
            } finally { busy = false }
        }
    }
    LaunchedEffect(Unit) { run() }
    val available = info.str("state") == "available" && error == null
    val message = error ?: if (updated) "更新完成，服务已重新连接。" else when (info.str("state")) {
        "unsupported" -> "此服务器未启用在线更新。"
        "rolled_back" -> "新版启动失败，已恢复上一个版本。"
        "failed" -> "下载或校验失败，已保留当前版本。"
        "available" -> "安装时服务会短暂重启，完成后自动重连。"
        "current" -> "已是最新正式版。"
        "no_release" -> "还没有可用的正式版。"
        "downloading" -> "正在下载并校验安装包…"
        "restarting", "idle" -> "正在等待服务重新连接…"
        else -> "正在检查 GitHub 正式版…"
    }
    Page("后端更新", back, maxWidth = 560.dp) {
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(palette.surfaceContainerHighest).padding(24.dp)) {
            Icon(if (updated) Icons.Default.CheckCircle else Glyph.DnsOutlined, null, Modifier.size(34.dp), tint = palette.primary)
            Text("羽铃服务端", Modifier.padding(top = 18.dp, bottom = 10.dp), style = MaterialTheme.typography.titleLarge)
            Text("当前版本  ${info.str("current").ifEmpty { "—" }}    ${info.str("arch")}")
            if (info.str("latest").isNotEmpty()) Text("最新版本  ${info.str("latest")}")
            if (busy) LinearProgressIndicator(Modifier.padding(top = 20.dp).fillMaxWidth())
            Text(message, Modifier.padding(top = 18.dp), style = MaterialTheme.typography.bodyMedium)
        }
        Spacer(Modifier.height(16.dp))
        if (!busy) WideButton(if (available) Glyph.SystemUpdateAltRounded else Icons.Default.Refresh,
            if (available) "更新到 ${info.str("latest")}" else "重新检查", true) { run(available) }
    }
}
