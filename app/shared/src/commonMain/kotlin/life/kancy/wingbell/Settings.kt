@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
package life.kancy.wingbell

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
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

internal fun String.segment() = encodeURLPathPart()

@Composable
internal fun Modifier.settingsCard(): Modifier =
    fillMaxWidth().clip(RoundedCornerShape(22.dp)).background(cardColor)

@Composable
internal fun <T> SettingsRows(
    items: List<T>, modifier: Modifier = Modifier, dividerStart: Dp = 16.dp, content: @Composable (T) -> Unit
) {
    if (items.isEmpty()) return
    Column(modifier.settingsCard()) {
        items.forEachIndexed { index, item ->
            if (index > 0) HorizontalDivider(
                Modifier.padding(start = dividerStart, end = 16.dp), color = palette.outlineVariant.copy(alpha = .5f)
            )
            content(item)
        }
    }
}

@Composable
private fun SettingsGroup(section: SettingsSection) {
    Text(section.title, Modifier.padding(start = 16.dp, bottom = 8.dp), color = palette.primary,
        style = MaterialTheme.typography.labelLarge)
    SettingsRows(section.rows, dividerStart = 56.dp) { it() }
    Spacer(Modifier.height(20.dp))
}

@Composable
private fun Setting(
    icon: ImageVector, label: String, detail: String = "",
    arrow: ImageVector? = Glyph.ChevronRight, selectable: Boolean = false, extra: (@Composable () -> Unit)? = null, action: (() -> Unit)? = null
) {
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

// Filter before grouping so empty sections never leave a header behind.
private class SettingsSection(val title: String, private val query: String) {
    val rows = mutableListOf<@Composable () -> Unit>()
    private val showAll = query.isEmpty() || title.contains(query, ignoreCase = true)

    fun item(
        icon: ImageVector, label: String, detail: String = "", arrow: ImageVector? = Glyph.ChevronRight,
        selectable: Boolean = false, keywords: String = "", extra: (@Composable () -> Unit)? = null,
        action: (() -> Unit)? = null
    ) {
        if (!showAll && !label.contains(query, ignoreCase = true) && !detail.contains(query, ignoreCase = true) &&
            !keywords.contains(query, ignoreCase = true)) return
        rows.add { Setting(icon, label, detail, arrow, selectable, extra, action) }
    }
}

@Composable
internal fun SettingsList(
    inbox: Mailbox, s: Snapshot, go: (String) -> Unit, alert: (String) -> Unit,
    search: SearchState = remember { SearchState() }
) {
    val scope = rememberCoroutineScope()
    val device = inbox.device
    var confirm by remember { mutableStateOf(false) }
    var localOnly by remember { mutableStateOf(false) }
    val searching = search.active == SearchTarget.Settings
    var query by remember(searching, AppLanguage.current) { mutableStateOf("") }
    val focus = LocalFocusManager.current
    fun navigate(route: String) {
        if (searching) focus.clearFocus()
        go(route)
    }
    fun closeSearch() {
        if (search.active != SearchTarget.Settings) return
        focus.clearFocus()
        search.close(SearchTarget.Settings)
    }

    val term = query.trim()
    val sections = mutableListOf<SettingsSection>()
    fun group(title: String, content: SettingsSection.() -> Unit) {
        val section = SettingsSection(title, term).apply(content)
        if (section.rows.isNotEmpty()) sections.add(section)
    }
    group(UiText.pairing) {
        item(Glyph.LinkRounded, if (s.account?.paired == true) UiText.pairAgain else UiText.pair,
            if (s.account?.paired == true) UiText.keepHistory else UiText.scanHint) { navigate("pair") }
        if (s.account?.paired == true) item(Glyph.LinkOff, UiText.unpair, arrow = null) { confirm = true }
    }
    if (s.linked) {
        group(UiText.access) {
            item(Glyph.DevicesOutlined, UiText.myDevices, UiText.deviceHint) { navigate("devices") }
            if (s.admin) item(Glyph.ManageAccountsOutlined, UiText.users, UiText.usersHint) { navigate("users") }
            item(Glyph.KeyRounded, UiText.keys, UiText.myKeysHint) { navigate("keys") }
        }
    }
    if (s.account?.paired == true) {
        group(UiText.notifications) {
            item(Glyph.NotificationsOutlined, if (device.notificationsAllowed()) UiText.allowed else UiText.denied, s.routes.joinToString(" → ") { it.uppercase() }.ifBlank {
                if (device.platform == "android") UiText.receiving else UiText.noPush
            }, arrow = null) { device.settings("details") }
            if (device.platform == "android") {
                item(Glyph.TrackChangesOutlined, UiText.liveUpdates, arrow = null) { device.settings("live") }
                item(Glyph.QuickreplyOutlined, UiText.banners, arrow = null) { device.settings("replies") }
            }
            fun togglePrivacy(value: Boolean) {
                scope.launch {
                    try { inbox.configure(value) } catch (e: Exception) { alert(failureMessage(e)) }
                }
            }
            item(Glyph.VisibilityOffOutlined, UiText.privateMode, UiText.privateHint, arrow = null,
                extra = { Switch(s.mail.private, ::togglePrivacy) }) { togglePrivacy(!s.mail.private) }
            item(Glyph.Sync, UiText.checkPush, arrow = null) { device.enablePush() }
            if (device.platform == "android") item(Glyph.BatterySaverOutlined, UiText.battery,
                UiText.batteryHint, Glyph.OpenInNewRounded) { device.settings("battery") }
        }
        group(UiText.server) {
            if (s.admin) item(Glyph.SystemUpdateAltRounded, UiText.serverUpdate, UiText.serverHint) { navigate("update") }
            item(Glyph.DnsOutlined, s.account.url, s.account.id, selectable = true)
            item(Glyph.HubOutlined, if (s.online) UiText.online else UiText.notOnline, if (s.revoked) UiText.revoked else "WebSocket · HTTPS")
        }
    }
    val archives = s.account?.archives.orEmpty()
    if (archives.isNotEmpty()) group(UiText.history) {
        archives.forEach { record ->
            val id = record.str("id")
            item(Glyph.HistoryRounded, runCatching { Url(record.str("url")).host }.getOrDefault(record.str("url")),
                id, arrow = null) { navigate("history/$id") }
        }
    }
    group(UiText.app) {
        val language = AppLanguage.selection?.displayName
            ?: (UiText.systemLanguage + " · " + AppLanguage.current.displayName)
        item(Glyph.Language, UiText.language, language, keywords = AppLanguage.entries.joinToString(" ") { it.displayName }) {
            navigate("language")
        }
        item(Glyph.InfoOutlineRounded, UiText.about,
            keywords = "${UiText.checkUpdates} ${UiText.project} ${UiText.licenses} ${device.version}", extra = {
            inbox.releases.available?.let { Badge(containerColor = palette.primary, contentColor = palette.onPrimary) { Text(UiText.newVersion, Modifier.padding(horizontal = 5.dp, vertical = 3.dp)) } }
        }) { navigate("about") }
        item(Glyph.HistoryRounded, UiText.storage, keywords = UiText.clearHistory) { navigate("storage") }
    }

    val normalScroll = rememberScrollState()
    val resultsScroll = rememberScrollState()
    LaunchedEffect(query, searching) { if (searching) resultsScroll.scrollTo(0) }
    GlassPage(UiText.settings, field = if (searching) {{
        SearchBox(query, { query = it }, ::closeSearch, UiText.searchSettings)
    }} else null) { top ->
        val distance = with(LocalDensity.current) { 12.dp.roundToPx() }
        val bottom = if (LocalSplit.current || searching) 28.dp else 108.dp
        AnimatedContent(
            targetState = sections,
            contentKey = { it.isEmpty() },
            modifier = Modifier.align(Alignment.TopCenter).widthIn(max = 720.dp).fillMaxSize(),
            transitionSpec = { searchMotion(targetState.isEmpty(), distance, horizontal = false) },
            label = "Settings results"
        ) { visible ->
            if (visible.isEmpty()) {
                Box(Modifier.fillMaxSize().padding(top = top, bottom = bottom)) {
                    Empty(UiText.noMatchingSettings, UiText.tryKeyword, Glyph.SearchOffRounded)
                }
            } else {
                Column(Modifier.fillMaxSize().verticalScroll(if (searching) resultsScroll else normalScroll)
                    .navigationBarsPadding().padding(start = 16.dp, end = 16.dp, top = top + 12.dp, bottom = bottom)) {
                    visible.forEach { section ->
                        key(section.title) {
                            SettingsGroup(section)
                        }
                    }
                }
            }
        }
    }
    if (confirm) Confirm(UiText.unpairTitle, UiText.unpairDetails, UiText.unpair, { confirm = false }) {
        confirm = false
        scope.launch {
            try { inbox.unlink() } catch (e: Exception) {
                if (e is CancellationException) throw e
                localOnly = true
            }
        }
    }
    if (localOnly) Confirm(UiText.unreachable, UiText.localUnpairDetails, UiText.localUnpair, { localOnly = false }) {
        localOnly = false
        scope.launch {
            try { inbox.unlink(localOnly = true) } catch (e: Exception) {
                if (e is CancellationException) throw e
                alert(UiText.saveFailed)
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
        dismissButton = { TextButton(close) { Text(UiText.cancel) } })
}

@Composable
internal fun SettingsOverlay(visible: Boolean, content: @Composable () -> Unit) {
    AnimatedVisibility(visible, enter = slideInHorizontally { it / 3 } + fadeIn(),
        exit = slideOutHorizontally { it / 3 } + fadeOut()) {
        Surface(Modifier.fillMaxSize(), color = pageColor, content = content)
    }
}

/** Shared frame for secondary pages: header, centered column and system insets. */
@Composable
internal fun Page(
    title: String, back: (() -> Unit)?, refresh: (() -> Unit)? = null,
    maxWidth: Dp = 680.dp, scroll: ScrollState = rememberScrollState(), background: Color = palette.surface,
    content: @Composable ColumnScope.() -> Unit
) {
    Column(Modifier.fillMaxSize().background(background)) {
        PageBar(title, back, refresh?.let { { IconButton(it) { Icon(Icons.Default.Refresh, UiText.refresh) } } })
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
        route == "language" -> LanguagePage(inbox.device, back)
        route == "storage" -> StoragePage(inbox, s, back, alert)
        route == "about" -> About(inbox, go, back, alert)
        route == "licenses" -> Licenses(back)
        route.startsWith("history/") -> {
            var archive by remember(route) { mutableStateOf<Mailbox?>(null) }
            LaunchedEffect(route) {
                try {
                    archive = inbox.archive(s.account?.archives.orEmpty().first { it.str("id") == route.substringAfter('/') })
                } catch (e: Exception) {
                    if (e is CancellationException) throw e
                    alert(UiText.historyError)
                    back()
                }
            }
            archive?.let { box ->
                DisposableEffect(box) { onDispose { box.closeArchive() } }
                val saved by box.updates.collectAsState()
                Home(box, saved, closeArchive = back)
            }
        }
        route == "keys" -> KeyManager(inbox, s, back, alert)
        route == "devices" -> MyDevices(inbox, s, back, alert)
        route == "users" -> UserManager(inbox, s, back, alert)
        route == "update" -> ServerUpdate(inbox, back)
    }
}

private fun formatSize(bytes: Long): String {
    if (bytes < 1024 * 1024) return "${bytes / 1024} KiB"
    val tenths = bytes * 10 / (1024 * 1024)
    return "${tenths / 10}.${tenths % 10} MiB"
}

@Composable
private fun StoragePage(inbox: Mailbox, s: Snapshot, back: () -> Unit, alert: (String) -> Unit) {
    val scope = rememberCoroutineScope()
    val account = s.account
    val ids = listOfNotNull(account?.id) + account?.archives.orEmpty().map { it.str("id") }
    val sizes = remember(account?.id) { mutableStateMapOf<String, StorageUsage>() }
    var refresh by remember { mutableIntStateOf(0) }
    var selected by remember { mutableStateOf<String?>(null) }
    var clearing by remember { mutableStateOf(false) }
    LaunchedEffect(ids, refresh, s.mail.index.revision) {
        for (id in ids) {
            if (id != account?.id && id in sizes) continue
            try { sizes[id] = inbox.storage(id) }
            catch (e: Exception) {
                if (e is CancellationException) throw e
                alert(UiText.historyError)
            }
        }
    }
    Page(UiText.storage, back, refresh = { sizes.clear(); refresh++ }) {
        if (ids.isEmpty()) Text(UiText.noChats, Modifier.padding(16.dp))
        SettingsRows(ids) { id ->
            val usage = sizes[id]
            Column(Modifier.fillMaxWidth().padding(16.dp)) {
                Text(if (id == account?.id && s.linked) UiText.currentHistory else UiText.history,
                    style = MaterialTheme.typography.titleMedium)
                Text(id, color = palette.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(usage?.let { UiText.storageSize(it.messages, formatSize(it.bytes)) } ?: "…",
                        Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                    TextButton({ selected = id }, enabled = !clearing && usage != null && usage.messages > 0,
                        colors = ButtonDefaults.textButtonColors(contentColor = palette.error)) { Text(UiText.clearHistory) }
                }
            }
        }
        Text(UiText.storageHint, Modifier.padding(16.dp), color = palette.onSurfaceVariant,
            style = MaterialTheme.typography.bodyMedium)
    }
    selected?.let { id ->
        Confirm(UiText.clearHistory, UiText.confirmClear(id), UiText.clear, { selected = null }, destructive = true) {
            selected = null
            clearing = true
            scope.launch {
                try { sizes[id] = inbox.storage(id, clear = true) }
                catch (e: Exception) {
                    if (e is CancellationException) throw e
                    alert(UiText.deleteFailed)
                } finally { clearing = false }
            }
        }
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
    Page(UiText.about, back, maxWidth = 540.dp) {
        BellLogo(116.dp, Modifier.align(Alignment.CenterHorizontally))
        Text(UiText.appName, Modifier.align(Alignment.CenterHorizontally).padding(top = 10.dp, bottom = 6.dp),
            style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
        Text(device.aboutVersion, Modifier.align(Alignment.CenterHorizontally).padding(bottom = 24.dp),
            style = MaterialTheme.typography.bodyMedium, color = palette.onSurfaceVariant)
        val latest = updates.available
        entry(
            if (latest != null) Glyph.DownloadRounded else Glyph.SystemUpdateAltRounded,
            when { updates.checking -> UiText.checking; latest != null -> UiText.download; else -> UiText.checkUpdates },
            when {
                latest != null -> UiText.versions(device.version.substringBefore('-'), latest)
                updates.checking -> ""
                updates.failed -> UiText.checkError
                updates.checked -> UiText.latestApp
                else -> ""
            },
            { if (updates.checking) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp) else small(if (latest != null) Glyph.OpenInNewRounded else Icons.Default.Refresh) }
        ) {
            if (updates.checking) return@entry
            if (latest != null) { if (!updates.openRelease()) alert(UiText.browserError) } else scope.launch { updates.check(manual = true) }
        }
        rule()
        entry(Glyph.CodeRounded, UiText.project, trailing = { small(Glyph.OpenInNewRounded) },
            hold = { clipboard.setText(AnnotatedString(PROJECT)); alert(UiText.linkCopied) }) { if (!device.open(PROJECT)) alert(UiText.copyHint) }
        rule()
        entry(Glyph.DescriptionOutlined, UiText.licenses, trailing = { small(Glyph.ChevronRight) }) { go("licenses") }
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
    } else Page(UiText.licenses, back) {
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
    var error by remember(AppLanguage.current) { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var choosingLanguage by remember { mutableStateOf(false) }
    val focus = LocalFocusManager.current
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
                    status == 403 -> UiText.invalidCode
                    status == 429 -> UiText.rateLimited
                    status >= 500 -> UiText.tunnelError(status)
                    else -> UiText.pairError
                }
            } finally {
                busy = false
            }
        }
    }
    if (replacing) Confirm(UiText.pairAgainTitle, UiText.pairAgainDetails, UiText.continuePairing, { replacing = false }) {
        replacing = false
        submit()
    }
    fun scan() = inbox.device.scan { result ->
        if (result == null) return@scan
        val invite = pairingInvite(result)
        if (invite == null) error = UiText.badInvite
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
        PageBar(if (firstRun) UiText.pair else UiText.connect, if (firstRun) null else ({ if (!busy) back() }),
            if (firstRun) ({
                TextButton({ focus.clearFocus(); choosingLanguage = true }, enabled = !busy) {
                    Icon(Glyph.Language, UiText.language, Modifier.size(20.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(AppLanguage.current.displayName)
                }
                TextButton(back, Modifier.padding(end = 8.dp), enabled = !busy) { Text(UiText.skip) }
            }) else null)
        Box(Modifier.fillMaxSize().navigationBarsPadding(), contentAlignment = Alignment.Center) {
            Column(Modifier.verticalScroll(rememberScrollState()).padding(24.dp).widthIn(max = 440.dp).fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally) {
                BellLogo(88.dp)
                Text(UiText.appName, Modifier.padding(top = 8.dp, bottom = 24.dp), style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold)
                OutlinedButton(::scan, Modifier.fillMaxWidth().height(52.dp), enabled = !busy) {
                    Icon(Glyph.QrCodeScanner, null)
                    Spacer(Modifier.width(8.dp))
                    Text(UiText.scanQr)
                }
                Row(Modifier.padding(vertical = 18.dp), verticalAlignment = Alignment.CenterVertically) {
                    HorizontalDivider(Modifier.weight(1f))
                    Text(UiText.manual, Modifier.padding(horizontal = 14.dp))
                    HorizontalDivider(Modifier.weight(1f))
                }
                TextField(url, { url = it }, Modifier.fillMaxWidth(), singleLine = true, shape = RoundedCornerShape(16.dp), colors = fields,
                    leadingIcon = { Icon(Glyph.DnsOutlined, null) }, label = { Text(UiText.serverAddress) }, placeholder = { Text("https://push.example.com") },
                    keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri))
                Spacer(Modifier.height(12.dp))
                TextField(code, { code = it }, Modifier.fillMaxWidth(), singleLine = true, shape = RoundedCornerShape(16.dp), colors = fields,
                    leadingIcon = { Icon(Glyph.KeyRounded, null) }, label = { Text(UiText.pairingCode) },
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Password))
                if (error.isNotEmpty()) Text(error, Modifier.fillMaxWidth().padding(top = 12.dp), color = palette.error)
                Button({
                    when {
                        !valid() -> error = UiText.checkPairing
                        inbox.current.account?.paired == true -> replacing = true
                        else -> submit()
                    }
                }, Modifier.padding(top = 20.dp).fillMaxWidth().height(54.dp), enabled = !busy) {
                    Text(if (busy) UiText.connecting else UiText.confirmPair)
                }
                Text(UiText.verifyAddress, Modifier.padding(top = 6.dp),
                    style = MaterialTheme.typography.bodySmall, color = palette.onSurfaceVariant)
            }
        }
    }
    if (firstRun) {
        BackHandler(choosingLanguage) { choosingLanguage = false }
        SettingsOverlay(choosingLanguage) {
            LanguagePage(inbox.device) { choosingLanguage = false }
        }
    }
}
