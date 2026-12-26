@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)
package life.kancy.wingbell

import androidx.compose.animation.*
import androidx.compose.animation.core.tween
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
fun Row.channel() = str("channel").takeUnless { it.isBlank() || it == "general" } ?: UiText.defaultChat

data class Thread(val key: String, val name: String, val rows: List<Row>, val group: Row?,
                  val unread: Int = rows.count { !it.yes("read") },
                  val anchor: Long? = rows.firstOrNull { it.num("expires") > epoch() }?.num("id")) {
    val latest = rows.firstOrNull()
    val preview by lazy {
        latest?.let { row ->
            listOf(row.str("title"), messagePreview(row.str("body")))
                .filter(String::isNotBlank).distinct().joinToString(" · ").replace('\n', ' ')
        } ?: group?.rows("members").orEmpty().let { members ->
            UiText.memberCount(members.size) + members.joinToString(UiText.separator) { it.channel() }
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
        Thread(it,group?.str("name") ?: messages.firstOrNull()?.channel() ?: UiText.group,messages,group,
            index.unread[it] ?: messages.count { m -> !m.yes("read") },
            index.anchors[it] ?: messages.firstOrNull { m -> m.num("expires") > epoch() }?.num("id"))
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
                                TextButton({ scope.launch { inbox.restore() } }) { Text(UiText.retry) }
                            }
                        }
                    }
                } else {
                    val device = inbox.device
                    val firstLaunch = remember(inbox) {
                        snapshot.account == null && device.preference("setup") == null
                    }
                    key(snapshot.account?.id, snapshot.linked) {
                        CompositionLocalProvider(LocalGlass provides device.glass) { Home(inbox, snapshot, firstLaunch) }
                    }
                }
            }
        }
    }
}

@Composable
private fun UndoPill(data: SnackbarData) {
    SwipeToDismissBox(rememberSwipeToDismissBoxState(), backgroundContent = {}, onDismiss = { data.dismiss() }) {
        Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
            Surface(shape = CircleShape, color = palette.inverseSurface, contentColor = palette.inverseOnSurface, shadowElevation = 3.dp) {
                Row(Modifier.padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(data.visuals.message, Modifier.weight(1f, false), maxLines = 1, overflow = TextOverflow.Ellipsis,
                        style = MaterialTheme.typography.bodyMedium)
                    TextButton(data::performAction, colors = ButtonDefaults.textButtonColors(contentColor = palette.inversePrimary)) { Text(UiText.undo) }
                }
            }
        }
    }
}

@Composable
internal fun Home(inbox: Mailbox, snapshot: Snapshot, firstLaunch: Boolean = false, closeArchive: (() -> Unit)? = null) {
    val device = inbox.device
    val scope = rememberCoroutineScope()
    val notice = remember { SnackbarHostState() }
    val undo = remember { SnackbarHostState() }
    var route by remember { mutableStateOf(if(snapshot.account == null && device.preference("setup") == null) "pair" else "") }
    var open by remember { mutableStateOf<String?>(null) }
    var selection by remember { mutableStateOf(setOf<String>()) }
    var deletion by remember { mutableStateOf<Pair<String, Set<String>>?>(null) }
    var create by remember { mutableStateOf(false) }
    val archived = closeArchive != null
    val drafts = remember { mutableMapOf<String, Draft>() }
    val search = remember { SearchState() }
    val searching = search.active == SearchTarget.Inbox
    var tip by remember { mutableStateOf(firstLaunch && device.platform=="android" && device.preference("powerTip")==null) }
    var composing by remember { mutableStateOf(false) }
    val pager = rememberPagerState { 3 }
    val threads = remember(snapshot.mail, AppLanguage.current) { snapshot.mail.threads() }
    val needsReply = if (snapshot.linked) snapshot.mail.index.questions else 0
    val focused by inbox.focus.collectAsState()
    LaunchedEffect(snapshot.problem) {
        snapshot.problem?.let { notice.showSnackbar(it); inbox.dismissProblem() }
    }
    LaunchedEffect(threads) {
        val active = threads.mapTo(mutableSetOf()) { it.key }
        drafts.keys.retainAll(active)
        selection = selection.intersect(active)
        if (open !in active) {
            open = null
            search.close(SearchTarget.Chat)
        }
    }
    val thread = threads.firstOrNull { it.key == open }
    fun selectTab(index: Int) {
        search.clear()
        selection = emptySet()
        if (index != 0) open = null
        scope.launch { pager.animateScrollToPage(index) }
    }
    LaunchedEffect(focused, snapshot.mail.cursor) {
        if (focused == null) return@LaunchedEffect
        if (snapshot.account == null) return@LaunchedEffect
        val target = snapshot.mail.items.firstOrNull { it.num("id") == focused } ?: inbox.read { rows(listOf(focused!!)).firstOrNull() }
        if (target == null) {
            // The notification may arrive before its message; the sync moves the cursor.
            if (snapshot.mail.cursor >= focused!!) {
                inbox.focus.value = null
                notice.showSnackbar(UiText.messageGone)
            }
            return@LaunchedEffect
        }
        route = ""
        search.clear()
        selection = emptySet()
        open = target.thread()
        pager.scrollToPage(0)
    }
    fun back() {
        when {
            selection.isNotEmpty() -> selection = emptySet()
            search.active != null && route.isEmpty() -> search.clear()
            route == "licenses" -> route = "about"
            route.isNotEmpty() -> { device.setPreference("setup","yes"); route="" }
            open != null -> open = null
            archived -> closeArchive.invoke()
            else -> selectTab(0)
        }
    }
    BackHandler(archived || route.isNotEmpty() || open != null || selection.isNotEmpty() || search.active != null || pager.currentPage != 0) { back() }
    val alert: (String)->Unit = { msg -> scope.launch { notice.currentSnackbarData?.dismiss(); notice.showSnackbar(msg) } }
    val clipboard = LocalClipboardManager.current
    val links: (String) -> Unit = remember {
        { url ->
            if (webAddress(url) == null) alert(UiText.webOnly)
            else if (!device.open(url)) scope.launch {
                notice.currentSnackbarData?.dismiss()
                if (notice.showSnackbar(UiText.linkError, UiText.copyLink, duration = SnackbarDuration.Short) == SnackbarResult.ActionPerformed)
                    clipboard.setText(AnnotatedString(url))
            }
        }
    }
    fun remove(ids: Set<Long>, chats: Set<String>? = null) {
        val previous = open
        scope.launch {
            try {
                val owner = snapshot.account?.id ?: return@launch
                val deleted = inbox.delete(if (chats == null) ids else inbox.read { chatKeys(chats) })
                selection = emptySet()
                if (deleted.size == 0) return@launch alert(UiText.messageChanged)
                val label = if (chats == null) UiText.deletedMessages(deleted.size) else UiText.deletedChats(chats.size)
                undo.currentSnackbarData?.dismiss()
                try {
                    if (undo.showSnackbar(label, UiText.undo,duration=SnackbarDuration.Short)!=SnackbarResult.ActionPerformed) return@launch
                    val restored = inbox.undo(owner,deleted)
                    if (open == null && pager.currentPage == 0 && !searching && selection.isEmpty() &&
                        inbox.current.mail.threads().any { it.key == previous }) open = previous
                    if (restored < deleted.size) alert(UiText.partialRestore)
                } catch (e: Exception) {
                    if (e is CancellationException) throw e
                    alert(UiText.undoFailed)
                } finally {
                    withContext(NonCancellable) { inbox.discard(owner, deleted) }
                }
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                alert(UiText.deleteFailed)
            }
        }
    }
    BoxWithConstraints(Modifier.fillMaxSize().imePadding()) {
        val paneWidth=(maxWidth*.35f).coerceIn(320.dp,440.dp)
        val wide = maxWidth >= 840.dp && maxWidth > maxHeight
        CompositionLocalProvider(LocalSplit provides wide, LocalLinks provides links) {
        val pill: (@Composable () -> Unit)? = if (undo.currentSnackbarData == null) null else ({ SnackbarHost(undo) { UndoPill(it) } })
        Box(Modifier.fillMaxSize()) {
            val conversationScroll = rememberLazyListState()
            val conversationList: @Composable () -> Unit = {
                val list = threads
                val picked = threads.filter { it.key in selection }
                val selectedChats = picked.mapTo(mutableSetOf()) { it.key }
                val canGroup = picked.size>=2 && picked.none { it.key.startsWith("peer/") || it.anchor == null }
                val actions = buildList<Pair<String,()->Unit>> {
                    if (selection.isNotEmpty()) {
                        if (snapshot.linked && canGroup) add(UiText.createGroup to { create=true })
                        val all = list.all { it.key in selection }
                        add((if (all) UiText.deselectAll else UiText.selectAll) to { selection=if(all) emptySet() else list.map { it.key }.toSet() })
                        add(UiText.markRead to { scope.launch { runCatching { inbox.mark(inbox.read { chatKeys(selectedChats) }) }.onFailure { alert(failureMessage(it)) } }; selection=emptySet() })
                        if (picked.any { it.latest != null }) add(UiText.delete to {
                            val names = picked.singleOrNull()?.let { UiText.quoted(it.name) } ?: UiText.theseChats(picked.size)
                            deletion = names to selectedChats
                        })
                    }
                }
                Box(Modifier.fillMaxSize()) {
                    GlassPage(if (selection.isNotEmpty()) UiText.selectedChats(selection.size) else if (archived) UiText.history else UiText.chats,
                        if (selection.isNotEmpty()) ::back else closeArchive, actions, selecting = selection.isNotEmpty(),
                        background = SolidColor(if (darkSurface) palette.surface else palette.surfaceContainerLowest),
                        search = if (archived && selection.isEmpty() && !searching) ({ search.open(SearchTarget.Inbox) }) else null
                    ) { top ->
                    Refreshable(inbox, snapshot.linked && selection.isEmpty(), top, alert) {
                    if (list.isEmpty()) Box(Modifier.fillMaxSize().padding(top = top, bottom = 86.dp)) {
                        Spacer(Modifier.fillMaxSize().verticalScroll(rememberScrollState()))
                        Empty(UiText.noChats, if(archived) "" else if(snapshot.linked) UiText.pullDown else UiText.pairHint)
                    } else LazyColumn(Modifier.widthIn(max = 760.dp).fillMaxSize().align(Alignment.TopCenter),
                        state = conversationScroll, contentPadding = PaddingValues(start=8.dp,end=8.dp,top=top+4.dp,bottom=110.dp)) {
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
                                        Icon(Icons.Default.Check, UiText.chosen, Modifier.size(25.dp)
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
                    Messages(inbox,snapshot,item,if(wide) null else ({open=null}),::remove,alert,
                        searchState = search, target = SearchTarget.Chat,
                        draft = drafts.getOrPut(item.key) { Draft() }, archived = archived)
                } else ConversationCanvas {
                    BellLogo(104.dp, Modifier.alpha(.09f))
                }
            }
            val pages: @Composable () -> Unit = {
                HorizontalPager(pager,modifier=Modifier.fillMaxSize(),userScrollEnabled=selection.isEmpty() && !wide && !archived && search.active == null) { index ->
                    when(index) {
                        0 -> if(wide) detail(thread) else conversationList()
                        1 -> Messages(inbox,snapshot,null,null,::remove,alert,
                            searchState = search, target = SearchTarget.Pending, onComposing = { composing = it })
                        2 -> SettingsList(inbox, snapshot, { route = it }, alert, search)
                    }
                }
            }
            val inboxPane: @Composable () -> Unit = {
                SearchPane(searching) { active ->
                    if (active) {
                        Messages(inbox, snapshot, null, null, ::remove, alert,
                            archived = archived, searchState = search, target = SearchTarget.Inbox)
                    } else if (wide) conversationList() else pages()
                }
            }
            val backdrop = rememberLayerBackdrop()
            val fog = if (device.glass) backdrop else null
            val dock: @Composable BoxScope.() -> Unit = {
                val dockTarget = when (pager.currentPage) {
                    1 -> SearchTarget.Pending
                    2 -> SearchTarget.Settings
                    else -> SearchTarget.Inbox
                }
                val visible = !archived && selection.isEmpty() && search.active != dockTarget &&
                    !(!wide && dockTarget == SearchTarget.Pending && composing)
                androidx.compose.animation.AnimatedVisibility(
                    visible = visible, modifier = Modifier.align(Alignment.BottomCenter),
                    enter = fadeIn(tween(165, 55)) + slideInVertically(tween(225)) { it / 3 },
                    exit = fadeOut(tween(125)) + slideOutVertically(tween(160)) { it / 3 }
                ) {
                    Box(Modifier.fillMaxWidth()) {
                        Dock(fog, pager.currentPage, needsReply, ::selectTab,
                            dockTarget.label, { search.open(dockTarget) }, hasUpdate = inbox.releases.available != null)
                    }
                }
            }
            Row(Modifier.fillMaxSize()) {
                if (wide) {
                    Box(Modifier.width(paneWidth).fillMaxHeight()) {
                        Box(Modifier.fillMaxSize().layerBackdrop(backdrop)) {
                            CompositionLocalProvider(LocalUndo provides pill) { inboxPane() }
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
                            Box(Modifier.fillMaxSize().layerBackdrop(backdrop)) { inboxPane() }
                            dock()
                        }
                    }
                } }
            }
        }
        // Keep the inbox mounted below so its tab, scroll positions and drafts survive.
        var shown by remember { mutableStateOf(route) }
        if (route.isNotEmpty()) shown = route
        SettingsOverlay(route.isNotEmpty()) {
            SettingsPage(shown, inbox, snapshot, { route = it }, ::back, alert)
        }
        }
        SnackbarHost(notice,Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(bottom=92.dp).widthIn(max=440.dp))
    }
    deletion?.let { (names, chats) ->
        AlertDialog(onDismissRequest = { deletion = null }, title = { Text(UiText.deleteChatsTitle) },
            text = { Text(UiText.deleteChatsDetails(names, chats.sumOf { snapshot.mail.index.counts[it] ?: 0 })) },
            confirmButton = {
                Button({ deletion=null; remove(emptySet(), chats) }, colors = ButtonDefaults.buttonColors(containerColor = palette.error, contentColor = palette.onError)) { Text(UiText.deleteChat) }
            },
            dismissButton = { TextButton({deletion=null}) { Text(UiText.cancel) } })
    }
    if(create) GroupEditor(inbox,threads,null,selection,{create=false}) { create=false;selection=emptySet();open=it;selectTab(0) }
    // The language switch must be reachable before the first permission or power prompt.
    if (!archived && route != "pair" && !tip) LaunchedEffect(device) { device.onUiReady() }
    if (tip && route != "pair") {
        fun close(){tip=false;device.setPreference("powerTip","yes")}
        AlertDialog(onDismissRequest=::close,icon={Icon(Glyph.BatterySaverOutlined,null)},title={Text(UiText.powerTitle)},text={Text(UiText.powerDetails)},
            confirmButton={Button({
                close()
                if (!device.settings("details")) alert(UiText.powerHint)
            }){Text(UiText.goSettings)}},
            dismissButton={TextButton(::close){Text(UiText.notNow)}})
    }
}
