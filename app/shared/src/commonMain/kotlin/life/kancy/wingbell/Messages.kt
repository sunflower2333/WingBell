@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class,androidx.compose.foundation.ExperimentalFoundationApi::class)
package life.kancy.wingbell

import androidx.compose.animation.*
import androidx.compose.foundation.*
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.layout.onSizeChanged
import top.yukonga.miuix.kmp.glass.GlassNavigationBarDefaults
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.*
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.collectLatest
import kotlinx.datetime.*
import kotlinx.serialization.json.*
import top.yukonga.miuix.kmp.blur.*
import top.yukonga.miuix.kmp.glass.glassPanel
import top.yukonga.miuix.kmp.glass.glassPress
import top.yukonga.miuix.kmp.material.GlassShape
import kotlin.time.Instant
import kotlin.uuid.Uuid

@Composable
internal fun Refreshable(
    inbox: Mailbox, enabled: Boolean, top: Dp, alert: (String) -> Unit,
    content: @Composable BoxScope.() -> Unit
) {
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    val state = rememberPullToRefreshState()
    Box(Modifier.fillMaxSize().pullToRefresh(busy, state, enabled = enabled, onRefresh = {
        if (!busy) scope.launch {
            busy = true
            try { inbox.sync() }
            catch (e: Exception) {
                if (e is CancellationException) throw e
                alert(failureMessage(e))
            } finally { busy = false }
        }
    })) {
        content()
        if (enabled) PullToRefreshDefaults.Indicator(
            state = state, isRefreshing = busy, modifier = Modifier.align(Alignment.TopCenter).padding(top = top)
        )
    }
}

internal val searchFields = listOf("channel", "title", "body", "peer_subject", "peer_from", "peer_to")

internal fun Row.matches(query: String, day: LocalDate?): Boolean {
    if (day != null && dayOf(num("created")) != day) return false
    val term = query.trim()
    return term.isEmpty() || searchFields.any { str(it).contains(term, ignoreCase = true) } ||
        channel().contains(term, ignoreCase = true)
}

internal enum class SearchTarget {
    Inbox, Pending, Chat, Settings;

    val label: String get() = when (this) {
        Inbox -> UiText.searchAll
        Pending -> UiText.searchPending
        Chat -> UiText.searchChat
        Settings -> UiText.searchSettings
    }
}

private sealed interface MessageContent {
    class Results(val keys: List<Long>, val rows: Map<Long, Row>) : MessageContent
    data object Empty : MessageContent
    data class NoMatch(val byDate: Boolean) : MessageContent
}

/** Both panes share one owner, including while a toolbar is animating out. */
@Stable
internal class SearchState {
    var active by mutableStateOf<SearchTarget?>(null)
        private set

    fun open(target: SearchTarget) {
        active = target
    }

    fun close(target: SearchTarget) {
        if (active == target) clear()
    }

    fun clear() { active = null }
}

@Composable
internal fun Messages(inbox:Mailbox, snapshot:Snapshot, thread:Thread?, back:(()->Unit)?,
             remove:(Set<Long>)->Unit, alert:(String)->Unit,
             searchState: SearchState, target: SearchTarget, onComposing:(Boolean)->Unit={},
             archived:Boolean=false, draft:Draft=remember { Draft() }) {
    val scope=rememberCoroutineScope()
    val pending=thread==null
    val scroll=rememberLazyListState()
    val frame=rememberLayerBackdrop()
    val globalSearch = target == SearchTarget.Inbox
    // Keep the outgoing global search pane intact until its exit animation finishes.
    val search = globalSearch || searchState.active == target
    var query by remember(search) { mutableStateOf("") }
    val split = LocalSplit.current
    var selected by remember { mutableStateOf(setOf<Long>()) }
    LaunchedEffect(draft.reply, selected.isNotEmpty()) {
        if (pending) onComposing(draft.reply != null || selected.isNotEmpty())
    }
    var date by remember(search) { mutableStateOf<LocalDate?>(null) }
    var showDate by remember(search) { mutableStateOf(false) }
    var edit by remember { mutableStateOf(false) }
    val focus by inbox.focus.collectAsState()
    val filter = HistoryFilter(thread?.key, pending && !globalSearch, query, date)
    val revision = snapshot.mail.index.revision
    var results by remember(inbox, thread?.key) { mutableStateOf(MessageContent.Results(emptyList(), emptyMap())) }
    LaunchedEffect(inbox, filter, revision, snapshot.linked) {
        if (snapshot.account == null || (filter.pending && !snapshot.linked)) {
            results = MessageContent.Results(emptyList(), emptyMap())
            return@LaunchedEffect
        }
        try {
            if (filter.query.isNotBlank() && !filter.pending && snapshot.mail.index.total > 1000) delay(120)
            val keys = inbox.read { keys(filter) }
            // Keep a page on either side of the viewport. Searching, jumping and
            // selecting all use keys, so an image-heavy thread never loads in full.
            val pageSize = 24
            snapshotFlow { scroll.firstVisibleItemIndex / pageSize }.collectLatest { page ->
                val from = ((page - 1) * pageSize).coerceIn(0, keys.size)
                val end = ((page + 2) * pageSize).coerceAtMost(keys.size)
                val wanted = keys.subList(from, end).toMutableSet()
                focus?.let { if (it in keys) wanted.add(it) }
                val loaded = inbox.read { rows(wanted) }.associateBy { it.num("id") }
                results = MessageContent.Results(keys, loaded)
            }
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            alert(failureMessage(e))
        }
    }
    val visible = results.keys
    val body = when {
        visible.isNotEmpty() -> results
        search -> MessageContent.NoMatch(date != null)
        else -> MessageContent.Empty
    }
    LaunchedEffect(query, date) { if (search) scroll.scrollToItem(0) }
    var reading by remember { mutableStateOf<Long?>(null) }
    val article = results.rows[reading]
    LaunchedEffect(snapshot.linked, revision, draft.reply) {
        val question = draft.reply ?: return@LaunchedEffect
        if (!snapshot.linked || !inbox.read { rows(listOf(question.num("id"))).any { it.waiting() } }) draft.clear()
    }
    val ids = remember(visible) { visible.toSet() }
    LaunchedEffect(ids) {
        selected = selected.intersect(ids)
        if (reading !in ids) reading = null
        if (!search && draft.quote?.num("id") !in ids) draft.quote = null
    }
    val focusManager = LocalFocusManager.current
    fun closeSearch() {
        if (searchState.active == target) {
            focusManager.clearFocus()
            searchState.close(target)
        }
    }
    fun mark(marked:Set<Long>) {
        scope.launch { try{inbox.mark(marked)}catch(e:Exception){alert(failureMessage(e))} }
    }
    BackHandler(article != null || searchState.active == target || draft.reply!=null || selected.isNotEmpty()) {
        when { article != null -> reading=null;selected.isNotEmpty()->selected=emptySet();draft.reply!=null ->draft.clear();else->closeSearch() }
    }
    LaunchedEffect(focus,thread?.key,visible.firstOrNull()) {
        if(focus!=null && !pending) {
            val index=visible.indexOf(focus)
            if(index>=0){
                scroll.scrollToItem(index)
                val row = results.rows[focus] ?: inbox.read { rows(listOf(visible[index])).firstOrNull() }
                if(row?.waiting() == true) draft.reply = row
                inbox.focus.value=null
            }
        } else if(!pending && scroll.firstVisibleItemIndex<=1 && visible.isNotEmpty())scroll.scrollToItem(0)
    }
    val actions=buildList<Pair<String,()->Unit>> {
        if(selected.isNotEmpty()){
            val quoted = selected.singleOrNull()?.let { results.rows[it] }
            if(!pending && !archived && quoted != null && quoted.num("expires") > epoch() && snapshot.linked) add(UiText.quote to {
                draft.reply=null;draft.quote=quoted;selected=emptySet()
                closeSearch()
            })
            add((if(selected==ids)UiText.deselectAll else UiText.selectAll) to {selected=if(selected==ids) emptySet() else ids})
            add(UiText.delete to {remove(selected);selected=emptySet()})
        } else{
            if(thread?.group!=null && snapshot.linked && !archived)add(UiText.manageGroup to {edit=true})
            if (!search) add(UiText.search to { searchState.open(target) })
            add(UiText.markAllRead to { mark(ids) })
        }
    }
    var pull by remember { mutableFloatStateOf(0f) }
    var status by remember { mutableStateOf("") }
    val density=LocalDensity.current
    val threshold=with(density){64.dp.toPx()}
    val connection=remember(threshold,snapshot.linked,pending,search) {
        object:NestedScrollConnection{
            override fun onPreScroll(available:Offset,source:NestedScrollSource):Offset {
                if(pull==0f || available.y<=0f)return Offset.Zero
                val used=minOf(available.y,pull)
                pull-=used
                return Offset(0f,used)
            }
            override fun onPostScroll(consumed:Offset,available:Offset,source:NestedScrollSource):Offset {
                if(source!=NestedScrollSource.UserInput || !snapshot.linked || pending ||
                    search || status.isNotEmpty() || available.y>=0f)return Offset.Zero
                pull=(pull-available.y*.66f).coerceAtMost(threshold*1.5f)
                return Offset(0f,available.y)
            }
            override suspend fun onPreFling(available:Velocity):Velocity {
                val start=pull>=threshold
                pull=0f
                if(start) {
                    status=UiText.refreshing
                    scope.launch {
                        val startTime = kotlin.time.TimeSource.Monotonic.markNow()
                        val result = try {
                            inbox.sync()
                            UiText.upToDate
                        } catch (e: Exception) {
                            if (e is CancellationException) throw e
                            UiText.refreshFailed
                        }
                        delay(540L - startTime.elapsedNow().inWholeMilliseconds)
                        status = result
                        delay(850)
                        status=""
                    }
                }
                return if(start) available else Velocity.Zero
            }
        }
    }
    val space by animateDpAsState(if(status.isNotEmpty()) 50.dp else with(density){pull.toDp()})
    var barHeight by remember { mutableStateOf(0.dp) }
    val canSend = article == null && !search && selected.isEmpty() && snapshot.linked && !archived &&
        (thread?.group!=null || (thread?.anchor != null && !thread.key.startsWith("peer/")) || draft.reply!=null)
    val systemBottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val dockSpace = if (pending && !split && !search && selected.isEmpty()) 88.dp else 10.dp
    val bottomSpace = if (canSend) maxOf(76.dp, barHeight) else dockSpace
    Box(Modifier.fillMaxSize()) {
        GlassPage(if(selected.isNotEmpty()) UiText.selectedMessages(selected.size) else thread?.name ?: article?.channel() ?: UiText.pending,
            when { article != null -> ({reading=null}); selected.isNotEmpty() -> ({selected=emptySet()}); else -> back },
            if(article != null || (pending && selected.isEmpty())) emptyList() else actions,
            source = frame,
            selecting = selected.isNotEmpty(),
            inline = selected.isNotEmpty(),
            background = if (pending) androidx.compose.ui.graphics.SolidColor(pageColor) else conversationWash(),
            field = if(article == null && search && selected.isEmpty()) {{
                SearchBox(query, { query = it }, ::closeSearch, if (date == null) target.label else UiText.keyword) {
                    DateFilter(date?.toString(), if (snapshot.mail.index.total == 0) null else ({ showDate = true }), { date = null })
                }
            }} else null
        ) { top ->
            Refreshable(inbox, pending && snapshot.linked && selected.isEmpty(), top, alert) {
            val distance = with(density) { 12.dp.roundToPx() }
            AnimatedContent(
                targetState = body,
                // Only switch scenes when the type changes. Keep the outgoing rows during their fade.
                contentKey = { it::class },
                modifier = Modifier.align(Alignment.TopCenter).widthIn(max = 760.dp).fillMaxSize()
                    .clipToBounds().nestedScroll(connection),
                transitionSpec = { searchMotion(targetState is MessageContent.NoMatch, distance, horizontal = false) },
                label = "Message results"
            ) { content ->
                if (content !is MessageContent.Results) {
                    Box(Modifier.fillMaxSize().padding(top = top, bottom = maxOf(86.dp, bottomSpace) + systemBottom)) {
                        Spacer(Modifier.fillMaxSize().verticalScroll(rememberScrollState()))
                        if (content is MessageContent.NoMatch) {
                            Empty(UiText.noMatch, if (content.byDate) UiText.tryDate else UiText.tryKeyword, Glyph.SearchOffRounded)
                        } else {
                            Empty(if (pending) UiText.noPending else if (thread.group != null) UiText.groupCreated else UiText.noChats,
                                when {
                                    archived -> ""
                                    thread?.group != null -> thread.group.rows("members").joinToString(UiText.separator) { it.channel() }
                                    !snapshot.linked -> UiText.pairHint
                                    pending -> UiText.pullDown
                                    else -> ""
                                },
                                if (pending) Glyph.DoneAllRounded else Glyph.InboxOutlined)
                        }
                    }
                    return@AnimatedContent
                }
                val rows = content.keys
                LazyColumn(Modifier.fillMaxSize(),state=scroll,reverseLayout=!pending,
                    contentPadding=PaddingValues(start=16.dp,end=16.dp,top=top+6.dp,bottom=bottomSpace+systemBottom+4.dp+space),
                    verticalArrangement=Arrangement.spacedBy(12.dp,if(pending)Alignment.Top else Alignment.Bottom)) {
                    if(search && !pending) item(key="results") { ResultCount(rows.size) }
                    itemsIndexed(rows,key={_,id->id}) { index,id ->
                        val m = content.rows[id]
                        if (m == null) {
                            Spacer(Modifier.fillMaxWidth().height(100.dp))
                            return@itemsIndexed
                        }
                        val active=id in selected || draft.reply?.num("id")==id
                        val stamp=m.num("created")
                        val older=content.rows[rows.getOrNull(if(pending)index-1 else index+1)]
                        fun toggle(){selected=if(id in selected)selected-id else selected+id}
                        Column {
                            if(older==null || dayOf(older.num("created"))!=dayOf(stamp)) {
                                Row(Modifier.fillMaxWidth().padding(start=4.dp,top=4.dp,bottom=12.dp),
                                    verticalAlignment=Alignment.CenterVertically, horizontalArrangement=Arrangement.spacedBy(12.dp)) {
                                    Text(dayLabel(stamp),color=palette.onSurfaceVariant,style=MaterialTheme.typography.labelLarge)
                                    HorizontalDivider(color=palette.outlineVariant.copy(alpha=.6f))
                                }
                            }
                            MessageCard(m,snapshot.mail,active,pending,snapshot.linked,selected.isNotEmpty(),inbox,
                                onClick={
                                    if(selected.isNotEmpty())toggle() else {
                                        if(!m.yes("read"))mark(setOf(id))
                                        if (globalSearch && !archived) {
                                            closeSearch()
                                            inbox.focus.value = id
                                        } else if(snapshot.linked && !archived && m.waiting()) {
                                            if (!draft.sending && draft.reply?.num("id") != id) {draft.clear();draft.reply=m}
                                            closeSearch()
                                        } else reading=id
                                    }
                                },onHold=::toggle)
                        }
                    }
                }
            }
            }
            AnimatedVisibility(article != null,
                enter = slideInHorizontally { it / 5 } + fadeIn(), exit = slideOutHorizontally { it / 5 } + fadeOut()) {
                val current = rememberUpdatedState(article)
                val message = current.value ?: remember { article } ?: return@AnimatedVisibility
                ConversationCanvas {
                    SelectionContainer {
                        Column(Modifier.widthIn(max=760.dp).fillMaxSize().verticalScroll(rememberScrollState())
                            .padding(start=22.dp,end=22.dp,top=top+18.dp,bottom=32.dp+systemBottom)) {
                            if (message.str("peer_from").isNotBlank()) Box(Modifier.padding(bottom = 10.dp)) {
                                PeerHeader(message, snapshot.mail, inbox.takeIf { snapshot.linked })
                            } else if (message.yes("from_user") && message.str("peer_thread").isNotBlank()) {
                                Box(Modifier.align(Alignment.End)) { PickupBadge(inbox.takeIf { snapshot.linked }, message, snapshot.mail) }
                            }
                            Text(message.str("peer_subject").ifBlank {message.str("title")},
                                style=MaterialTheme.typography.headlineSmall, fontWeight=FontWeight.Bold)
                            Text(dayLabel(message.num("created"))+"  "+shortTime(message.num("created"),false),
                                Modifier.padding(top=10.dp), style=MaterialTheme.typography.bodyMedium, color=palette.onSurfaceVariant)
                            HorizontalDivider(Modifier.padding(vertical=18.dp))
                            MessageExtras(message)
                            Body(message)
                        }
                    }
                }
            }
            if(space>0.dp) Row(Modifier.align(Alignment.BottomCenter).padding(bottom=bottomSpace+systemBottom)
                .fillMaxWidth().height(space),verticalAlignment=Alignment.CenterVertically,horizontalArrangement=Arrangement.Center){
                if(status==UiText.refreshing) CircularProgressIndicator(Modifier.size(15.dp),strokeWidth=2.dp)
                Text(status.ifEmpty {if(pull>=threshold)UiText.releaseRefresh else UiText.pullUp},Modifier.padding(horizontal=6.dp),fontSize=13.sp,maxLines=1)
            }
        }
        // Sample the message layer without recording the floating button into its own backdrop.
        if (!pending) {
            val away by remember(scroll, density) {
                val thresholdPx = with(density) { 100.dp.toPx() }
                derivedStateOf { scroll.firstVisibleItemIndex > 0 || scroll.firstVisibleItemScrollOffset > thresholdPx }
            }
            AnimatedVisibility(
                visible = away && article == null && draft.reply == null && space == 0.dp,
                modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = bottomSpace + systemBottom + 12.dp),
                enter = fadeIn(), exit = fadeOut()
            ) {
                JumpToLatest(if (LocalGlass.current) frame else null, if (search) UiText.lastResult else UiText.latest) {
                    scope.launch { scroll.animateScrollToItem(0) }
                }
            }
        }
        AnimatedVisibility(canSend, modifier=Modifier.align(Alignment.BottomCenter).navigationBarsPadding()
            .widthIn(max=648.dp).onSizeChanged { barHeight=with(density) { it.height.toDp() } },
            enter = fadeIn() + slideInVertically { it / 2 }, exit = fadeOut() + slideOutVertically { it / 2 }) {
            ComposeBar(inbox,snapshot,thread,draft,frame)
        }
    }
    if(showDate) {
        val days by produceState<Set<LocalDate>?>(null, inbox, thread?.key) {
            value = inbox.read { days(filter.copy(day = null, query = "")) }
        }
        val available = days ?: return
        fun utc(day: LocalDate) = day.atStartOfDayIn(TimeZone.UTC).toEpochMilliseconds()
        val picker=rememberDatePickerState(
            initialSelectedDateMillis = (date ?: available.maxOrNull())?.let(::utc),
            selectableDates = remember(available) { object : SelectableDates {
                override fun isSelectableDate(utcTimeMillis: Long) =
                    Instant.fromEpochMilliseconds(utcTimeMillis).toLocalDateTime(TimeZone.UTC).date in available
            } })
        DatePickerDialog({showDate=false},confirmButton={TextButton({
            date=picker.selectedDateMillis?.let { Instant.fromEpochMilliseconds(it).toLocalDateTime(TimeZone.UTC).date }
            showDate=false
        }){Text(UiText.ok)}},dismissButton={TextButton({showDate=false;date=null}){Text(UiText.clear)}}) { DatePicker(picker) }
    }
    if(edit)GroupEditor(inbox,snapshot.mail.threads(),thread?.group,emptySet(),{edit=false}){edit=false;if(it.isBlank())back?.invoke()}
}

@Composable
private fun JumpToLatest(backdrop: Backdrop?, label: String, onClick: () -> Unit) {
    val presses = remember { MutableInteractionSource() }
    Row(
        Modifier.glassPress(presses)
            .glassPanel(
                backdrop, GlassShape(24.dp), shading = false,
                material = GlassNavigationBarDefaults.material(), stroke = GlassNavigationBarDefaults.stroke(),
                fallback = Modifier.clip(CircleShape).background(palette.surfaceContainerHigh)
            )
            .clip(CircleShape)
            .clickable(presses, indication = null, role = Role.Button, onClick = onClick)
            .heightIn(min = 48.dp).padding(horizontal = 18.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(Glyph.ArrowDownward, null, Modifier.size(18.dp), tint = palette.onSurface)
        Text(label, style = MaterialTheme.typography.labelLarge, color = palette.onSurface, maxLines = 1)
    }
}

@Composable
private fun ResultCount(count: Int) {
    Row(Modifier.fillMaxWidth(), Arrangement.Center, Alignment.CenterVertically) {
        HorizontalDivider(Modifier.width(28.dp))
        Text(UiText.results(count), Modifier.padding(horizontal = 12.dp),
            style = MaterialTheme.typography.labelMedium, color = palette.onSurfaceVariant)
        HorizontalDivider(Modifier.width(28.dp))
    }
}

@Composable
private fun Received(received: Boolean, color: Color = if (received) palette.primary else palette.onSurfaceVariant) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(if (received) Glyph.DoneAllRounded else Glyph.ScheduleRounded, null, Modifier.size(15.dp), color)
        Text(if (received) UiText.received else UiText.notReceived, Modifier.padding(start = 3.dp),
            style = MaterialTheme.typography.labelMedium, color = color)
    }
}

@Composable
private fun PickupBadge(inbox: Mailbox?, message: Row, mail: Mail) {
    val received = message.yes("peer_received")
    if (inbox == null || message.str("peer_thread").isBlank()) {
        val muted = message.yes("from_user") || !received
        Received(received, if (muted) palette.onSurfaceVariant else palette.primary)
        return
    }
    val id = message.num("id")
    var expanded by remember(id) { mutableStateOf(false) }
    Box {
        Row(Modifier.clip(RoundedCornerShape(12.dp))
            .clickable(role = Role.Button) { expanded = true }
            .heightIn(min = 30.dp).padding(horizontal = 5.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Received(received)
            Icon(Icons.Default.ArrowDropDown, null, Modifier.size(16.dp), palette.onSurfaceVariant)
        }
        DropdownMenu(expanded, { expanded = false }, modifier = Modifier.width(232.dp).heightIn(max = 300.dp),
            shape = RoundedCornerShape(20.dp), containerColor = palette.surfaceContainerHigh) {
            PickupList(inbox, message, mail)
        }
    }
}

/** The server returns only actual pickups. Never infer them from today's membership. */
@Composable
private fun PickupList(inbox: Mailbox, message: Row, mail: Mail) {
    val id = message.num("id")
    var members by remember(id) { mutableStateOf<List<Row>?>(null) }
    var problem by remember(id) { mutableStateOf<String?>(null) }
    val expired = message.num("expires") <= epoch()
    LaunchedEffect(id, expired, inbox) {
        if (expired) return@LaunchedEffect
        try {
            inbox.watchPickups(message).collect { members = it }
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            problem = if (e is ApiError && e.status == 404) UiText.pickupsUnavailable else failureMessage(e)
        }
    }
    Text(UiText.received + (members?.takeIf { it.isNotEmpty() }?.let { " · ${it.size}" } ?: ""),
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
        style = MaterialTheme.typography.titleSmall, color = palette.primary)
    val hint = when {
        expired -> UiText.pickupsExpired
        problem != null -> problem
        members?.isEmpty() == true -> UiText.noPickups
        else -> null
    }
    when {
        hint != null -> Text(hint, Modifier.padding(start = 16.dp, end = 16.dp, bottom = 12.dp),
            color = palette.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
        members == null -> Box(Modifier.fillMaxWidth().height(48.dp), contentAlignment = Alignment.Center) {
            CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
        }
        else -> members.orEmpty().forEach { member ->
            val name = member.str("channel").ifBlank { UiText.unknownMember }
            val ref = member.str("ref")
            val picture = mail.avatars.str(ref).ifBlank {
                mail.items.firstOrNull { it.str("avatar_ref") == ref }?.str("avatar").orEmpty()
            }
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Avatar(name, picture, 32.dp)
                Text(name, style = MaterialTheme.typography.bodyMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

@Composable
private fun PeerHeader(m: Row, mail: Mail, inbox: Mailbox?) {
    val from = m.str("peer_from")
    val to = m.str("peer_to")
    @Composable fun RowScope.member(name: String, avatar: String) =
        Row(Modifier.weight(1f, false), verticalAlignment = Alignment.CenterVertically) {
            Avatar(name, avatar, 23.dp)
            Text(name, Modifier.padding(start = 5.dp), maxLines = 1, overflow = TextOverflow.Ellipsis,
                style = MaterialTheme.typography.labelLarge, color = palette.primary)
        }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
            member(from, mail.avatar(m))
            if (to.isNotBlank()) {
                Text(UiText.sentTo, Modifier.padding(horizontal = 7.dp),
                    style = MaterialTheme.typography.labelMedium, color = palette.onSurfaceVariant)
                member(to, mail.recipientAvatar(m))
            }
        }
        Spacer(Modifier.width(6.dp))
        PickupBadge(inbox, m, mail)
    }
}

@Composable
private fun MessageCard(m:Row,mail:Mail,active:Boolean,pending:Boolean,linked:Boolean,selecting:Boolean,inbox:Mailbox,onClick:()->Unit,onHold:()->Unit) {
    val owner=m.yes("from_user")
    val shape=RoundedCornerShape(20.dp)
    val tone by animateColorAsState(when {
        active -> palette.secondaryContainer
        owner -> palette.primary.copy(alpha=.09f).compositeOver(cardColor)
        !pending && darkSurface -> palette.surfaceContainerHighest
        else -> cardColor
    })
    Column(Modifier.fillMaxWidth().clip(shape).background(tone)
        .border(1.dp,if(active)palette.primary else if(pending) palette.outlineVariant else palette.onSurface.copy(alpha=.065f),shape)
        .combinedClickable(onLongClick=onHold,onClick=onClick).padding(horizontal=15.dp,vertical=12.dp),
        verticalArrangement=Arrangement.spacedBy(8.dp)){
        val details = inbox.takeIf { linked && !selecting }
        if (m.str("peer_from").isNotBlank()) PeerHeader(m, mail, details)
        else if (pending) Row(verticalAlignment=Alignment.CenterVertically,horizontalArrangement=Arrangement.spacedBy(8.dp)){
            Avatar(m.channel(), mail.avatar(m), 26.dp)
            Text(m.channel(),color=palette.primary,style=MaterialTheme.typography.labelLarge,
                fontWeight=FontWeight.SemiBold,maxLines=1,overflow=TextOverflow.Ellipsis)
        }
        Row(verticalAlignment=Alignment.CenterVertically) {
            if (selecting) Icon(if (active) Icons.Default.CheckCircle else Glyph.RadioUnchecked,
                if (active) UiText.checked else UiText.unchecked, Modifier.padding(end=10.dp).size(22.dp),
                if (active) palette.primary else palette.outline)
            Text(m.str("peer_subject").ifEmpty { m.str("title") },Modifier.weight(1f).padding(end=10.dp),
                style=MaterialTheme.typography.titleMedium,fontWeight=FontWeight.SemiBold,maxLines=2,overflow=TextOverflow.Ellipsis)
            // Peer messages already carry this receipt in their header.
            if (owner && m.str("peer_from").isBlank()) PickupBadge(details, m, mail)
            if(!m.yes("read") && !selecting) Box(Modifier.padding(start=6.dp).size(8.dp).background(palette.primary,CircleShape))
            Text(shortTime(m.num("created"),false),Modifier.padding(start=8.dp),style=MaterialTheme.typography.labelMedium,color=palette.onSurfaceVariant)
        }
        MessageExtras(m)
        Snippet(m, !pending)
        if(m.str("display")=="live")LinearProgressIndicator(progress={m.num("progress")/100f},modifier=Modifier.fillMaxWidth())
        val status = when {
            m.str("display") == "question" -> when {
                m.yes("answered") -> UiText.answered
                !linked || !m.waiting() -> UiText.oldQuestion
                active && !selecting -> UiText.replying
                else -> UiText.tapReply
            }
            m.str("priority") == "urgent" -> UiText.urgent
            m.str("priority") == "high" -> UiText.important
            else -> null
        }
        if (status != null) Text(status, color = if (m.str("priority") == "urgent") palette.error else palette.primary,
            style = MaterialTheme.typography.labelLarge)
    }
}

@Composable
private fun MessageExtras(m: Row) {
    (m["mentions"] as? JsonArray)?.let {
        if (it.isNotEmpty()) Text(it.joinToString("  ") { peer -> "@" + peer.jsonPrimitive.content },
            color = palette.primary, style = MaterialTheme.typography.labelLarge, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
    (m["quote"] as? Row)?.let {
        QuotePreview(if (it.str("author") == "user") UiText.me else it.str("author"), it.str("text"))
    }
}
