@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)
package life.kancy.wingbell

import androidx.compose.animation.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.pager.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.navigationevent.NavigationEventInfo
import androidx.navigationevent.compose.NavigationBackHandler
import androidx.navigationevent.compose.rememberNavigationEventState
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
import top.yukonga.miuix.kmp.blur.*
import top.yukonga.miuix.kmp.theme.MiuixTheme

@Composable
fun BackHandler(enabled:Boolean,onBack:()->Unit) {
    val state=rememberNavigationEventState(currentInfo=NavigationEventInfo.None)
    NavigationBackHandler(state,isBackEnabled=enabled,onBackCompleted=onBack)
}

val palette @Composable get() = MaterialTheme.colorScheme
fun Row.choices() = (get("choices") as? JsonArray)?.map { it.jsonPrimitive.content }.orEmpty()
fun Row.waiting() = str("display") == "question" && !yes("answered") && num("expires") > epoch()
fun Row.channel() = str("channel").takeUnless { it.isBlank() || it == "general" } ?: "默认会话"

data class Thread(val key: String, val name: String, val rows: List<Row>, val group: Row?) {
    val unread = rows.count { !it.yes("read") }
    val latest = rows.firstOrNull()
    val preview by lazy {
        latest?.let { row ->
            listOf(row.str("title"), messagePreview(row.str("body")))
                .filter(String::isNotBlank).distinct().joinToString(" · ").replace('\n', ' ')
        } ?: group?.rows("members").orEmpty().let { members ->
            "${members.size} 位成员 · " + members.joinToString("、") { it.channel() }
        }
    }
    val time = (latest ?: group)?.num("created") ?: 0
}
fun Mail.threads(): List<Thread> {
    val rows = items.sortedWith(compareByDescending<Row>{it.num("created")}.thenByDescending { it.num("id") })
        .groupBy { it.thread() }
    val chats = groups.associateBy { "peer/" + it.str("id") }
    return (rows.keys + chats.keys).map {
        val group = chats[it]
        val messages = rows[it].orEmpty()
        Thread(it,group?.str("name") ?: messages.firstOrNull()?.channel() ?: "群聊",messages,group)
    }.sortedByDescending { it.time }
}

@Composable
fun WingBell(inbox: Mailbox, systemColors: ColorScheme? = null) {
    val dark = systemColors?.let { it.surface.luminance() < .5f } ?: isSystemInDarkTheme()
    val colors = systemColors ?: if (dark) nightColors else dayColors
    val scheme = remember(colors,dark) {
        if (dark) top.yukonga.miuix.kmp.theme.darkColorScheme(primary=colors.primary)
        else top.yukonga.miuix.kmp.theme.lightColorScheme(primary=colors.primary)
    }
    MiuixTheme(colors = scheme) {
        MaterialTheme(colorScheme = colors) {
            val snapshot by inbox.updates.collectAsState()
            Surface(Modifier.fillMaxSize(), color = palette.background) {
                if (!snapshot.ready) {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        if (snapshot.problem == null) CircularProgressIndicator() else {
                            val scope = rememberCoroutineScope()
                            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                Text(snapshot.problem.orEmpty())
                                TextButton({ scope.launch { inbox.restore() } }) { Text("重试") }
                            }
                        }
                    }
                } else key(snapshot.account?.id,snapshot.linked) {
                    CompositionLocalProvider(LocalGlass provides inbox.device.glass) { Home(inbox,snapshot) }
                }
            }
        }
    }
}

private const val UNDO = "撤销"

@Composable
private fun UndoPill(data: SnackbarData) {
    SwipeToDismissBox(rememberSwipeToDismissBoxState(), backgroundContent = {}, onDismiss = { data.dismiss() }) {
        Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
            Surface(shape = CircleShape, color = palette.inverseSurface, contentColor = palette.inverseOnSurface, shadowElevation = 3.dp) {
                Row(Modifier.padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(data.visuals.message, Modifier.weight(1f, false), maxLines = 1, overflow = TextOverflow.Ellipsis,
                        style = MaterialTheme.typography.bodyMedium)
                    TextButton(data::performAction, colors = ButtonDefaults.textButtonColors(contentColor = palette.inversePrimary)) { Text(UNDO) }
                }
            }
        }
    }
}

@Composable
internal fun Home(inbox: Mailbox, snapshot: Snapshot, closeArchive: (() -> Unit)? = null) {
    val device = inbox.device
    val scope = rememberCoroutineScope()
    val notice = remember { SnackbarHostState() }
    val undo = remember { SnackbarHostState() }
    var route by remember { mutableStateOf(if(snapshot.account == null && device.preference("setup") == null) "pair" else "") }
    var open by remember { mutableStateOf<String?>(null) }
    var selection by remember { mutableStateOf(setOf<String>()) }
    var deletion by remember { mutableStateOf<Pair<String, Set<Long>>?>(null) }
    var create by remember { mutableStateOf(false) }
    val archived = closeArchive != null
    val drafts = remember { mutableMapOf<String, Draft>() }
    var searching by remember { mutableStateOf(false) }
    var tip by remember { mutableStateOf(route=="pair" && device.platform=="android" && device.preference("powerTip")==null) }
    var composing by remember { mutableStateOf(false) }
    var pendingSearch by remember { mutableStateOf(false) }
    val pager = rememberPagerState { 3 }
    val threads = remember(snapshot.mail) { snapshot.mail.threads() }
    val needsReply = if (snapshot.linked) snapshot.mail.items.filter { it.waiting() }.sortedByDescending { it.num("created") } else emptyList()
    val focused by inbox.focus.collectAsState()
    LaunchedEffect(snapshot.problem) {
        snapshot.problem?.let { notice.showSnackbar(it); inbox.dismissProblem() }
    }
    LaunchedEffect(threads) {
        val active = threads.mapTo(mutableSetOf()) { it.key }
        drafts.keys.retainAll(active)
        selection = selection.intersect(active)
        if (open !in active) open = null
    }
    val thread = threads.firstOrNull { it.key == open }
    fun selectTab(index: Int) {
        selection = emptySet()
        if (index != 0) open = null
        scope.launch { pager.animateScrollToPage(index) }
    }
    LaunchedEffect(focused, snapshot.mail.cursor) {
        if (focused == null) return@LaunchedEffect
        val target = snapshot.mail.items.firstOrNull { it.num("id") == focused }
        if (target == null) {
            // The notification may arrive before its message; the sync moves the cursor.
            if (snapshot.mail.cursor >= focused!!) {
                inbox.focus.value = null
                notice.showSnackbar("消息已删除或已过期")
            }
            return@LaunchedEffect
        }
        route = ""
        searching = false
        selection = emptySet()
        open = target.thread()
        pager.scrollToPage(0)
    }
    fun back() {
        when {
            selection.isNotEmpty() -> selection = emptySet()
            searching && route.isEmpty() -> searching=false
            route == "licenses" -> route = "about"
            route.isNotEmpty() -> { device.setPreference("setup","yes"); route="" }
            open != null -> open = null
            archived -> closeArchive.invoke()
            else -> selectTab(0)
        }
    }
    BackHandler(archived || route.isNotEmpty() || open != null || selection.isNotEmpty() || searching || pager.currentPage != 0) { back() }
    var sessionCount by remember { mutableIntStateOf(1) }
    val alert: (String)->Unit = { msg -> scope.launch { notice.currentSnackbarData?.dismiss(); notice.showSnackbar(msg) } }
    val clipboard = LocalClipboardManager.current
    val links: (String) -> Unit = remember {
        { url ->
            if (webAddress(url) == null) alert("仅支持 HTTP 和 HTTPS 网页链接")
            else if (!device.open(url)) scope.launch {
                notice.currentSnackbarData?.dismiss()
                if (notice.showSnackbar("无法打开链接", "复制链接", duration = SnackbarDuration.Short) == SnackbarResult.ActionPerformed)
                    clipboard.setText(AnnotatedString(url))
            }
        }
    }
    fun remove(ids: Set<Long>, sessions: Int? = null) {
        val previous = open
        scope.launch {
            try {
                val deleted = inbox.delete(ids)
                selection = emptySet()
                if (thread != null && thread.group == null && thread.rows.all { it.num("id") in ids }) open = null
                if (deleted.isEmpty()) return@launch alert("消息已更新或已移除")
                val label = if (sessions == null) "已删除 ${deleted.size} 条消息" else "已删除 $sessions 个会话"
                undo.currentSnackbarData?.dismiss()
                if (undo.showSnackbar(label, UNDO,duration=SnackbarDuration.Short)!=SnackbarResult.ActionPerformed) return@launch
                try {
                    val restored = inbox.undo(snapshot.account?.id.orEmpty(),deleted)
                    if (open == null && pager.currentPage == 0 && !searching && selection.isEmpty() &&
                        inbox.current.mail.threads().any { it.key == previous }) open = previous
                    if (restored < deleted.size) alert("部分消息已过期或已有新进度")
                } catch (e: Exception) {
                    if (e is CancellationException) throw e
                    alert("恢复失败，请检查存储空间")
                }
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                alert("删除失败，请检查存储空间")
            }
        }
    }
    BoxWithConstraints(Modifier.fillMaxSize().imePadding()) {
        val paneWidth=(maxWidth*.35f).coerceIn(320.dp,440.dp)
        val wide = maxWidth >= 840.dp && maxWidth > maxHeight
        CompositionLocalProvider(LocalSplit provides wide, LocalLinks provides links) {
        val pill: (@Composable () -> Unit)? = if (undo.currentSnackbarData == null) null else ({ SnackbarHost(undo) { UndoPill(it) } })
        Box(Modifier.fillMaxSize()) {
            val conversationList: @Composable ()->Unit = list@{
                if (searching) {
                    Messages(inbox, snapshot, null, snapshot.mail.items, null, ::remove, alert,
                        archived = archived, pendingSearch = true, setSearch = { searching = it }, globalSearch = true)
                    return@list
                }
                val list = threads
                val picked = threads.filter { it.key in selection }
                val selectedIds = picked.flatMap { it.rows }.map { it.num("id") }.toSet()
                val canGroup = picked.size>=2 && picked.none { it.key.startsWith("peer/") }
                val actions = buildList<Pair<String,()->Unit>> {
                    if (selection.isNotEmpty()) {
                        if (snapshot.linked && canGroup) add("创建群聊" to { create=true })
                        val all = list.all { it.key in selection }
                        add((if (all) "取消全选" else "全选") to { selection=if(all) emptySet() else list.map { it.key }.toSet() })
                        add("标为已读" to { scope.launch { runCatching { inbox.mark(selectedIds) }.onFailure { alert(failureMessage(it)) } }; selection=emptySet() })
                        if (selectedIds.isNotEmpty()) add("删除" to {
                            val names = picked.singleOrNull()?.let { "「${it.name}」" } ?: "这 ${picked.size} 个会话"
                            sessionCount = picked.size
                            deletion = names to selectedIds
                        })
                    }
                }
                Box(Modifier.fillMaxSize()) {
                    GlassPage(if (selection.isNotEmpty()) "已选 ${selection.size} 个会话" else if (archived) "本机历史" else "会话",
                        if (selection.isNotEmpty()) ::back else closeArchive, actions,
                        background = SolidColor(if (darkSurface) palette.surface else palette.surfaceContainerLowest),
                        search = if (archived && selection.isEmpty()) ({ searching = true }) else null
                    ) { top ->
                    Refreshable(inbox, snapshot.linked && selection.isEmpty(), top, alert) {
                    if (list.isEmpty()) Box(Modifier.fillMaxSize().padding(top = top, bottom = 86.dp)) {
                        Spacer(Modifier.fillMaxSize().verticalScroll(rememberScrollState()))
                        Empty("暂无会话", if(archived) "" else if(snapshot.linked) "下拉刷新" else "配对设备以获取消息")
                    } else LazyColumn(Modifier.widthIn(max = 760.dp).fillMaxSize().align(Alignment.TopCenter),
                        contentPadding = PaddingValues(start=8.dp,end=8.dp,top=top+4.dp,bottom=110.dp)) {
                        itemsIndexed(list, key={_,t -> t.key}) { i,t ->
                            val selected = t.key in selection
                            val highlight = selected || (selection.isEmpty() && wide && open == t.key && pager.currentPage==0)
                            val before = selected && list.getOrNull(i-1)?.key in selection
                            val after = selected && list.getOrNull(i+1)?.key in selection
                            val top = if(before) 0.dp else 18.dp
                            val bottom = if(after) 0.dp else 18.dp
                            fun toggle() { selection = if (selected) selection-t.key else selection+t.key }
                            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(top,top,bottom,bottom))
                                .background(when {
                                    selected -> palette.secondaryContainer.copy(alpha=.72f)
                                    highlight -> palette.primaryContainer.copy(alpha=.56f)
                                    else -> Color.Transparent
                                })
                                .combinedClickable(onLongClick={toggle()},onClick={
                                    if(selection.isNotEmpty()) toggle() else {open=t.key;selectTab(0)}
                                }).padding(horizontal=16.dp,vertical=15.dp),verticalAlignment=Alignment.CenterVertically) {
                                Box {
                                    Avatar(t.name, when {
                                        t.group != null -> snapshot.mail.groupAvatar(t.group)
                                        t.key.startsWith("peer/") -> "group"
                                        else -> snapshot.mail.avatar(t.latest ?: emptyRow)
                                    })
                                    androidx.compose.animation.AnimatedVisibility(selected, Modifier.align(Alignment.BottomEnd).offset(2.dp, 2.dp),
                                        enter = scaleIn(), exit = scaleOut()) {
                                        Icon(Icons.Default.Check, "已选择", Modifier.size(25.dp)
                                            .background(palette.surface, CircleShape).padding(2.dp)
                                            .background(palette.primary, CircleShape).padding(3.dp), palette.onPrimary)
                                    }
                                }
                                Spacer(Modifier.width(14.dp))
                                Column(Modifier.weight(1f)) {
                                    Row(verticalAlignment=Alignment.CenterVertically) {
                                        Text(t.name,Modifier.weight(1f),style=MaterialTheme.typography.titleMedium,fontWeight=FontWeight.SemiBold,maxLines=1,overflow=TextOverflow.Ellipsis)
                                        Text(shortTime(t.time),style=MaterialTheme.typography.labelMedium,color=if(t.unread>0) palette.primary else palette.onSurfaceVariant)
                                    }
                                    Spacer(Modifier.height(5.dp))
                                    Row(verticalAlignment=Alignment.CenterVertically) {
                                        Text(t.preview,
                                            Modifier.weight(1f),color=palette.onSurfaceVariant,maxLines=1,overflow=TextOverflow.Ellipsis,style=MaterialTheme.typography.bodyMedium)
                                        if(t.unread>0) Badge(modifier=Modifier.padding(start=6.dp).sizeIn(minWidth=20.dp,minHeight=20.dp),containerColor=palette.primary) { Text("${t.unread}",color=palette.onPrimary) }
                                    }
                                }
                            }
                            if (i < list.lastIndex) {
                                val next = list[i+1].key
                                val nextActive = next in selection || (selection.isEmpty() && wide && open == next && pager.currentPage==0)
                                when {
                                    highlight != nextActive -> Spacer(Modifier.height(1.dp))
                                    highlight -> HorizontalDivider(color = palette.onSecondaryContainer.copy(alpha = .12f))
                                    else -> HorizontalDivider(Modifier.padding(start=82.dp, end=16.dp), color=palette.outlineVariant.copy(alpha=.55f))
                                }
                            }
                        }
                    }
                }
            }
            }
            }
            val detail: @Composable (Thread?)->Unit = { item ->
                if (item != null) key(item.key) {
                    Messages(inbox,snapshot,item,item.rows,if(wide) null else ({open=null}),::remove,alert,
                        draft = drafts.getOrPut(item.key) { Draft() }, archived = archived)
                } else ConversationCanvas {
                    BellLogo(104.dp, Modifier.alpha(.09f))
                }
            }
            val pages: @Composable () -> Unit = {
                HorizontalPager(pager,modifier=Modifier.fillMaxSize(),userScrollEnabled=selection.isEmpty() && !wide && !archived && !searching) { index ->
                    when(index) {
                        0 -> if(wide) detail(thread) else conversationList()
                        1 -> Messages(inbox,snapshot,null,needsReply,null,::remove,alert,
                            pendingSearch, { pendingSearch=it }, { composing=it })
                        2 -> SettingsList(inbox,snapshot,{route=it},alert)
                    }
                }
            }
            val backdrop = rememberLayerBackdrop()
            val fog = if (device.glass) backdrop else null
            val dock: @Composable BoxScope.() -> Unit = {
                val visible = selection.isEmpty() && !searching && (wide || pager.currentPage != 1 || (!composing && !pendingSearch))
                if (visible && !archived) Dock(fog, pager.currentPage, needsReply.size, ::selectTab, {
                    if (!wide && pager.currentPage == 1) pendingSearch=true
                    else { if (!wide) selectTab(0); searching=true }
                }, hasUpdate = inbox.releases.available != null)
            }
            Row(Modifier.fillMaxSize()) {
                if (wide) {
                    Box(Modifier.width(paneWidth).fillMaxHeight()) {
                        Box(Modifier.fillMaxSize().layerBackdrop(backdrop)) {
                            CompositionLocalProvider(LocalUndo provides pill) { conversationList() }
                        }
                        dock()
                    }
                    VerticalDivider()
                }
                CompositionLocalProvider(LocalUndo provides pill.takeUnless { wide }) { Box(Modifier.weight(1f)) {
                    if(wide) pages() else AnimatedContent(thread, contentKey = { it?.key }, transitionSpec = {
                        val direction = if(targetState != null) 1 else -1
                        (slideInHorizontally { direction*it/3 } + fadeIn()) togetherWith (slideOutHorizontally { -direction*it/4 } + fadeOut())
                    }) { show ->
                        if(show != null) detail(show) else Box {
                            Box(Modifier.fillMaxSize().layerBackdrop(backdrop)) { pages() }
                            dock()
                        }
                    }
                } }
            }
        }
        // Keep the inbox mounted below so its tab, scroll positions and drafts survive.
        var shown by remember { mutableStateOf(route) }
        if (route.isNotEmpty()) shown = route
        AnimatedVisibility(route.isNotEmpty(), enter = slideInHorizontally { it / 3 } + fadeIn(),
            exit = slideOutHorizontally { it / 3 } + fadeOut()) {
            Surface(Modifier.fillMaxSize(), color = pageColor) {
                SettingsPage(shown,inbox,snapshot,{route=it},::back,alert)
            }
        }
        }
        SnackbarHost(notice,Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(bottom=92.dp).widthIn(max=440.dp))
    }
    deletion?.let { (names, ids) ->
        AlertDialog(onDismissRequest = { deletion = null }, title = { Text("删除会话？") },
            text = { Text("将从本机删除${names}中的 ${ids.size} 条消息。服务器上的记录会保留。") },
            confirmButton = {
                Button({ deletion=null; remove(ids, sessionCount) }, colors = ButtonDefaults.buttonColors(containerColor = palette.error, contentColor = palette.onError)) { Text("删除会话") }
            },
            dismissButton = { TextButton({deletion=null}) { Text("取消") } })
    }
    if(create) GroupEditor(inbox,threads,null,selection,{create=false}) { create=false;selection=emptySet();open=it;selectTab(0) }
    if(tip) {
        fun close(){tip=false;device.setPreference("powerTip","yes")}
        AlertDialog(onDismissRequest=::close,icon={Icon(Glyph.BatterySaverOutlined,null)},title={Text("避免错过消息")},text={Text("请在羽铃的「耗电管理」或「电池」中选择「完全允许后台行为」或「不受限制」。这有助于及时收到消息和任务进度，但可能会增加耗电。")},
            confirmButton={Button({
                close()
                if (!device.settings("details")) alert("请长按羽铃图标，进入「应用详情」设置后台运行权限")
            }){Text("去设置")}},
            dismissButton={TextButton(::close){Text("暂不设置")}})
    }
}
