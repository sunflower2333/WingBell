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
        dismissButton = { TextButton(close) { Text(UiText.cancel) } })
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
            error = UiText.keysError
        } finally { busy = false }
    }
    LaunchedEffect(Unit) { load() }
    Page(UiText.keys, back, refresh = if (s.linked) ({ if (!busy) scope.launch { load() } }) else null) {
        if (!s.linked) return@Page Notice(UiText.deviceExpired)
        Text(UiText.keysHint,
            style = MaterialTheme.typography.bodyMedium, lineHeight = 21.sp, color = palette.onSurfaceVariant)
        Spacer(Modifier.height(20.dp))
        WideButton(Icons.Default.Add, UiText.newKey, !busy) { creating = true }
        Spacer(Modifier.height(24.dp))
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth().padding(bottom = 10.dp))
        Failure(error)
        if (keys?.isEmpty() == true) Notice(UiText.noKeys)
        keys.orEmpty().forEach { key ->
            Card {
                Icon(Glyph.KeyRounded, null, tint = palette.primary)
                Column(Modifier.weight(1f).padding(start = 16.dp)) {
                    Text(key.str("name"), maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyLarge)
                    Text((if (key.yes("legacy")) UiText.environment else dateTime(key.num("created"))) + " · " + key.str("id").takeLast(8),
                        style = MaterialTheme.typography.bodyMedium, color = palette.onSurfaceVariant)
                    if (key.yes("device_removed")) Text(UiText.keyDeviceRemoved,
                        style = MaterialTheme.typography.bodyMedium, color = palette.error)
                }
                TextButton({ revoking = key }, enabled = !busy) { Text(UiText.revoke, color = palette.error) }
            }
        }
    }
    if (creating) NameDialog(UiText.createKey, UiText.keyName, UiText.exampleKey, 64, UiText.create, close = { creating = false }) { name ->
        creating = false
        scope.launch {
            busy = true
            try {
                secret = inbox.call("POST", "/v1/keys", buildJsonObject { put("name", name) }).jsonObject.str("key")
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                alert(if (e is ApiError && e.status == 409) UiText.keyLimitReached else UiText.checkKeys)
            }
            load()
        }
    }
    secret?.let { value ->
        // Shown once, so only an explicit choice may dismiss it.
        AlertDialog({}, title = { Text(UiText.keyCreated) }, text = {
            Column {
                Text(UiText.keyOnce)
                Spacer(Modifier.height(16.dp))
                SelectionContainer { Text(value, fontFamily = FontFamily.Monospace) }
            }
        }, confirmButton = {
            Button({ clipboard.setText(AnnotatedString(value)); secret = null; alert(UiText.keyCopied) }) { Text(UiText.copyKey) }
        }, dismissButton = { TextButton({ secret = null }) { Text(UiText.close) } })
    }
    revoking?.let { key ->
        Confirm(UiText.revokeTitle, UiText.revokeDetails(key.str("name")), UiText.confirmRevoke, { revoking = null }, true) {
            revoking = null
            scope.launch {
                busy = true
                try { inbox.call("DELETE", "/v1/keys/${key.str("id").segment()}") }
                catch (e: Exception) {
                    if (e is CancellationException) throw e
                    alert(UiText.revokeUnconfirmed)
                }
                load()
            }
        }
    }
}

@Composable
internal fun MyDevices(inbox: Mailbox, s: Snapshot, back: () -> Unit, alert: (String) -> Unit) = Page(UiText.myDevices, back) {
    if (!s.linked) Notice(UiText.localExpired) else DevicePanel(inbox, null, 0, alert)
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
            error = if (e is ApiError && e.status == 404) UiText.devicesUnavailable else UiText.devicesError
        } finally { busy = false }
    }
    fun act(block: suspend () -> Unit) {
        if (busy) return
        scope.launch {
            busy = true
            try { block() }
            catch (e: Exception) {
                if (e is CancellationException) throw e
                alert(UiText.refreshDevicesError)
            } finally { busy = false }
        }
    }
    fun label(id: String) = notes[id]?.let { "$it（$id）" } ?: id
    LaunchedEffect(version) { load() }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(UiText.pairedDevices + (devices?.let { UiText.deviceCount(it.size) } ?: ""), Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
        IconButton({ scope.launch { load() } }, enabled = !busy) { Icon(Icons.Default.Refresh, UiText.refreshDevices) }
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
                    if (current) Text(UiText.thisDevice, color = palette.primary, style = MaterialTheme.typography.labelLarge)
                }
                if (id in notes) Text(id, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodyMedium, color = palette.onSurfaceVariant)
                Text(if (created == 0L) UiText.unknownPairTime else UiText.pairedOn(dateTime(created)),
                    style = MaterialTheme.typography.bodyMedium, color = palette.onSurfaceVariant)
            }
            Box {
                var menu by remember { mutableStateOf(false) }
                IconButton({ menu = true }, enabled = !busy) { Icon(Icons.Default.MoreVert, UiText.manageDevice(id)) }
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem({ Text(UiText.editNote) }, { menu = false; renaming = id })
                    if (!current && replace != null) DropdownMenuItem({ Text(UiText.replaceDevice) }, { menu = false; replacing = id })
                    if (!current) DropdownMenuItem({ Text(UiText.removeDevice, color = palette.error) }, { menu = false; revoking = id })
                }
            }
        }
    }
    if (user == null && devices != null) Text(UiText.unpairHint, style = MaterialTheme.typography.bodySmall)

    renaming?.let { id ->
        NameDialog(UiText.deviceNote, UiText.note, UiText.localNote, 24, UiText.save, notes[id].orEmpty(), true, { renaming = null }) { name ->
            renaming = null
            notes = if (name.isEmpty()) notes - id else notes + (id to name)
            inbox.device.setPreference(notesKey, JsonObject(notes.mapValues { JsonPrimitive(it.value) }).toString())
        }
    }
    replacing?.let { id ->
        Confirm(UiText.replaceTitle, UiText.replaceDetails(label(id)),
            UiText.generateReplacement, { replacing = null }) {
            replacing = null
            act { replace?.invoke(id) }
        }
    }
    revoking?.let { id ->
        val keys = devices?.firstOrNull { it.str("id") == id }?.num("keys") ?: 0
        var withKeys by remember(id) { mutableStateOf(false) }
        Confirm(UiText.removeTitle, UiText.removeDetails(label(id)),
            UiText.confirmRemove, { revoking = null }, extra = if (keys == 0L) null else ({
                Spacer(Modifier.height(12.dp))
                Row(Modifier.fillMaxWidth().toggleable(withKeys, role = Role.Checkbox) { withKeys = it }.padding(vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(withKeys, null)
                    Text(UiText.revokeDeviceKeys(keys), Modifier.padding(start = 12.dp))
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
            error = if (e is ApiError && e.status == 404) UiText.usersUnsupported else UiText.usersError
        } finally { busy = false }
    }
    LaunchedEffect(opened == null) { if (opened == null && s.admin) load() }
    opened?.let { user ->
        BackHandler(true) { opened = null }
        UserDetail(inbox, s, user, { opened = null }, alert)
        return
    }
    Page(UiText.users, back, refresh = { if (!busy) scope.launch { load() } }) {
        if (!s.admin) return@Page Notice(UiText.adminExpired)
        WideButton(Icons.Default.Person, UiText.createUser, !busy) { creating = true }
        Spacer(Modifier.height(18.dp))
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth().padding(bottom = 10.dp))
        Failure(error)
        if (users?.isEmpty() == true) Notice(UiText.noUsers)
        users.orEmpty().forEach { user ->
            Card({ if (!busy) opened = user }) {
                Box(Modifier.size(40.dp).background(palette.primaryContainer, CircleShape), contentAlignment = Alignment.Center) {
                    Icon(Icons.Default.Person, null, tint = palette.onPrimaryContainer)
                }
                Column(Modifier.weight(1f).padding(horizontal = 16.dp)) {
                    Text(user.str("name"), maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyLarge)
                    Text(UiText.userCounts(user.num("devices"), user.num("codes")),
                        style = MaterialTheme.typography.bodyMedium, color = palette.onSurfaceVariant)
                }
                Icon(Glyph.ChevronRight, null, Modifier.size(22.dp), tint = palette.onSurfaceVariant)
            }
        }
    }
    if (creating) NameDialog(UiText.createUser, UiText.username, UiText.exampleName, 64, UiText.create, close = { creating = false }) { name ->
        creating = false
        scope.launch {
            busy = true
            try {
                opened = inbox.call("POST", "/v1/admin/users", buildJsonObject { put("name", name) }).jsonObject
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                alert(if (e is ApiError && e.status == 409) UiText.nameTaken else UiText.createUserError)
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
            error = UiText.codeUnknown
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
            error = UiText.codeUnconfirmed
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
        if (!s.admin) return@Page Notice(UiText.adminExpired)
        if (codes == null && busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        Failure(error)
        val all = codes.orEmpty()
        if (all.size > 1) Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            all.forEachIndexed { index, code ->
                FilterChip(code == grant, { selected = code.str("id") }, {
                    Text((if (code.str("replaces_device").isEmpty()) UiText.pairingCode else UiText.replacementCode) + " ${all.size - index}")
                })
            }
        }
        if (grant != null) {
            PairingCard(inbox, name, grant, alert)
            Text(if (grant.str("replaces_device").isEmpty()) UiText.shareCode else UiText.replaceHint,
                Modifier.fillMaxWidth().padding(top = 12.dp), textAlign = TextAlign.Center)
        } else if (codes != null) Notice(UiText.noCodes)
        Spacer(Modifier.height(18.dp))
        WideButton(Glyph.QrCodeScanner, UiText.addCode, !busy) { scope.launch { add() } }
        if (grant != null) TextButton({ revoking = grant.str("id") }, Modifier.align(Alignment.CenterHorizontally), enabled = !busy) { Text(UiText.revokeCode) }
        Spacer(Modifier.height(18.dp))
        DevicePanel(inbox, user.str("id"), version, alert, replace = { add(it) }) { device ->
            codes = codes?.filterNot { it.str("replaces_device") == device }
        }
        Spacer(Modifier.height(28.dp))
        TextButton({ deleting = true }, Modifier.align(Alignment.CenterHorizontally), enabled = !busy) { Text(UiText.deleteUser, color = palette.error) }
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
                error = UiText.retryRefresh
            } finally { busy = false }
        }
    }
    revoking?.let { id ->
        Confirm(UiText.revokeCodeTitle, UiText.revokeCodeDetails, UiText.confirmRevoke, { revoking = null }, true) {
            revoking = null
            remove("$base/codes/${id.segment()}") { codes = codes?.filterNot { it.str("id") == id } }
        }
    }
    if (deleting) Confirm(UiText.deleteUserTitle, UiText.deleteUserDetails(name), UiText.confirmDelete, { deleting = false }, true) {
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
            if (image != null) Image(image, UiText.pairingQr, Modifier.fillMaxSize())
        }
    }
    val description: @Composable (Modifier) -> Unit = { modifier ->
        Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) {
            Text(UiText.appTitle(name), textAlign = TextAlign.Center, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
            grant.str("replaces_device").takeIf { it.isNotEmpty() }?.let { Text(UiText.replaceLabel(it), textAlign = TextAlign.Center) }
            Text(site, Modifier.padding(top = 8.dp, bottom = 14.dp), textAlign = TextAlign.Center, style = MaterialTheme.typography.bodyMedium)
            Text(UiText.expires(dateTime(grant.num("expires"))), textAlign = TextAlign.Center,
                style = MaterialTheme.typography.labelLarge, color = palette.primary)
            SelectionContainer(Modifier.padding(top = 12.dp, bottom = 6.dp)) {
                Text(code, textAlign = TextAlign.Center, fontFamily = FontFamily.Monospace, fontSize = 13.sp)
            }
            TextButton({ clipboard.setText(AnnotatedString(code)); alert(UiText.codeCopied) }) { Text(UiText.copyCode) }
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
        throw UpdateFailure(UiText.unknownVersion)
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
                    e !is ApiError -> UiText.offline
                    e.status == 401 || e.status == 403 -> UiText.adminRequired
                    e.status == 404 -> UiText.updateUnsupported
                    e.status == 409 -> UiText.checkAgain
                    else -> UiText.releasesError
                }
            } finally { busy = false }
        }
    }
    LaunchedEffect(Unit) { run() }
    val available = info.str("state") == "available" && error == null
    val message = error ?: if (updated) UiText.updated else when (info.str("state")) {
        "unsupported" -> UiText.updatesDisabled
        "rolled_back" -> UiText.rollback
        "failed" -> UiText.downloadError
        "available" -> UiText.restartHint
        "current" -> UiText.latestRelease
        "no_release" -> UiText.noRelease
        "downloading" -> UiText.downloading
        "restarting", "idle" -> UiText.waitingForServer
        else -> UiText.checkingGitHub
    }
    Page(UiText.serverUpdate, back, maxWidth = 560.dp) {
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(palette.surfaceContainerHighest).padding(24.dp)) {
            Icon(if (updated) Icons.Default.CheckCircle else Glyph.DnsOutlined, null, Modifier.size(34.dp), tint = palette.primary)
            Text(UiText.serverName, Modifier.padding(top = 18.dp, bottom = 10.dp), style = MaterialTheme.typography.titleLarge)
            Text(UiText.currentVersion(info.str("current").ifEmpty { "—" }, info.str("arch")))
            if (info.str("latest").isNotEmpty()) Text(UiText.latestVersion(info.str("latest")))
            if (busy) LinearProgressIndicator(Modifier.padding(top = 20.dp).fillMaxWidth())
            Text(message, Modifier.padding(top = 18.dp), style = MaterialTheme.typography.bodyMedium)
        }
        Spacer(Modifier.height(16.dp))
        if (!busy) WideButton(if (available) Glyph.SystemUpdateAltRounded else Icons.Default.Refresh,
            if (available) UiText.updateTo(info.str("latest")) else UiText.recheck, true) { run(available) }
    }
}
