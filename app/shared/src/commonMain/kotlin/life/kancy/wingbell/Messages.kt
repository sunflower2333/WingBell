@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class,androidx.compose.foundation.ExperimentalFoundationApi::class)
package life.kancy.wingbell

import androidx.compose.animation.*
import androidx.compose.foundation.*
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.layout.onSizeChanged
import top.yukonga.miuix.kmp.glass.GlassNavigationBarDefaults
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.*
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import kotlinx.coroutines.*
import kotlinx.datetime.*
import kotlinx.serialization.json.*
import top.yukonga.miuix.kmp.blur.*
import top.yukonga.miuix.kmp.glass.glassPanel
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

internal fun Row.matches(query: String, day: LocalDate?): Boolean =
    (day == null || dayOf(num("created")) == day) &&
        (query.isBlank() || listOf("channel", "title", "body", "peer_subject", "peer_from", "peer_to")
            .any { str(it).contains(query.trim(), ignoreCase = true) })

@Composable
internal fun Messages(inbox:Mailbox, snapshot:Snapshot, thread:Thread?, messages:List<Row>, back:(()->Unit)?,
             remove:(Set<Long>)->Unit, alert:(String)->Unit,
             pendingSearch:Boolean=false, setSearch:(Boolean)->Unit={}, onComposing:(Boolean)->Unit={},
             globalSearch:Boolean=false, archived:Boolean=false, draft:Draft=remember { Draft() }) {
    val scope=rememberCoroutineScope()
    val pending=thread==null
    val scroll=rememberLazyListState()
    val frame=rememberLayerBackdrop()
    var query by remember { mutableStateOf("") }
    var localSearch by remember { mutableStateOf(false) }
    val search = if (pending) pendingSearch else localSearch
    val split = LocalSplit.current
    var selected by remember { mutableStateOf(setOf<Long>()) }
    LaunchedEffect(draft.reply, selected.isNotEmpty()) {
        if (pending) onComposing(draft.reply != null || selected.isNotEmpty())
    }
    var date by remember { mutableStateOf<LocalDate?>(null) }
    var showDate by remember { mutableStateOf(false) }
    var edit by remember { mutableStateOf(false) }
    val visible=remember(messages,query,date) {
        messages.filter { it.matches(query, date) }
    }
    LaunchedEffect(query, date) { if (search) scroll.scrollToItem(0) }
    var reading by remember { mutableStateOf<Long?>(null) }
    val article = visible.firstOrNull { it.num("id") == reading }
    LaunchedEffect(snapshot.linked, messages, draft.reply) {
        val question = draft.reply ?: return@LaunchedEffect
        if (!snapshot.linked || messages.none { it.num("id") == question.num("id") && it.waiting() }) draft.clear()
    }
    val ids=visible.map { it.num("id") }.toSet()
    LaunchedEffect(ids) {
        selected = selected.intersect(ids)
        if (reading !in ids) reading = null
        if (draft.quote?.num("id") !in messages.map { it.num("id") }) draft.quote = null
    }
    val focus by inbox.focus.collectAsState()
    fun closeSearch(){ query=""; localSearch=false;setSearch(false);date=null }
    fun mark(marked:Set<Long>) {
        scope.launch { try{inbox.mark(marked)}catch(e:Exception){alert(failureMessage(e))} }
    }
    BackHandler(article != null || search || draft.reply!=null || selected.isNotEmpty()) {
        when { article != null -> reading=null;selected.isNotEmpty()->selected=emptySet();draft.reply!=null ->draft.clear();else->closeSearch() }
    }
    LaunchedEffect(focus,thread?.key,visible.firstOrNull()?.num("id")) {
        if(focus!=null && !pending) {
            val index=visible.indexOfFirst { it.num("id")==focus }
            if(index>=0){
                scroll.scrollToItem(index)
                if(visible[index].waiting())draft.reply=visible[index]
                inbox.focus.value=null
            }
        } else if(!pending && scroll.firstVisibleItemIndex<=1 && visible.isNotEmpty())scroll.scrollToItem(0)
    }
    val actions=buildList<Pair<String,()->Unit>> {
        if(selected.isNotEmpty()){
            if(!pending && !archived && selected.size==1 && snapshot.linked) add("引用" to {
                draft.reply=null;draft.quote=visible.firstOrNull{it.num("id") in selected};selected=emptySet()
                closeSearch()
            })
            add((if(selected==ids)"取消全选" else "全选") to {selected=if(selected==ids) emptySet() else ids})
            add("删除" to {remove(selected);selected=emptySet()})
        } else{
            if(thread?.group!=null && snapshot.linked && !archived)add("管理群聊" to {edit=true})
            add("搜索" to {localSearch=true})
            add("全部已读" to {mark(messages.map{it.num("id")}.toSet())})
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
                    status="正在刷新"
                    scope.launch {
                        val startTime = kotlin.time.TimeSource.Monotonic.markNow()
                        val result = try {
                            inbox.sync()
                            "已到最新"
                        } catch (e: Exception) {
                            if (e is CancellationException) throw e
                            "刷新失败，请重试"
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
        (thread?.group!=null || thread?.key?.startsWith("peer/")==false || draft.reply!=null)
    val systemBottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val dockSpace = if (pending && !split && !search && selected.isEmpty()) 88.dp else 10.dp
    val bottomSpace = if (canSend) maxOf(76.dp, barHeight) else dockSpace
    Box(Modifier.fillMaxSize()) {
        GlassPage(if(selected.isNotEmpty()) "已选 ${selected.size} 条" else thread?.name ?: article?.channel() ?: "待回复",
            when { article != null -> ({reading=null}); selected.isNotEmpty() -> ({selected=emptySet()}); else -> back },
            if(article != null || (pending && selected.isEmpty())) emptyList() else actions,
            source = frame,
            inline = selected.isNotEmpty(),
            background = if (pending) androidx.compose.ui.graphics.SolidColor(pageColor) else conversationWash(),
            search = if(pending && split && selected.isEmpty() && article == null) ({setSearch(true)}) else null,
            field = if(article == null && search && selected.isEmpty()) {{
                SearchBox(query,{query=it},::closeSearch,if(globalSearch)"搜索会话或消息" else if(pending)"搜索待回复消息" else "搜索当前会话",
                    date?.toString(),if(messages.isEmpty()) null else ({showDate=true}),{date=null})
            }} else null
        ) { top ->
            Refreshable(inbox, pending && snapshot.linked && selected.isEmpty(), top, alert) {
            Column(Modifier.align(Alignment.TopCenter).widthIn(max=760.dp).fillMaxSize()) {
                if(visible.isEmpty()) Box(Modifier.weight(1f).fillMaxWidth().nestedScroll(connection).padding(top=top,bottom=maxOf(86.dp,bottomSpace)+systemBottom),contentAlignment=Alignment.Center){
                    Spacer(Modifier.fillMaxSize().verticalScroll(rememberScrollState()))
                    Empty(if(search)"没有找到匹配的消息" else if(pending)"暂无待回复的消息" else if(thread?.group!=null)"群聊已创建" else "暂无会话",
                        when {
                            date != null -> "更换日期或清除日期筛选"
                            search -> "换个关键词试试"
                            archived -> ""
                            thread?.group != null -> thread.group.rows("members").joinToString("、") { it.channel() }
                            !snapshot.linked -> "配对设备以获取消息"
                            pending -> "下拉刷新"
                            else -> ""
                        },
                        if(search) Glyph.SearchOffRounded else if(pending) Glyph.DoneAllRounded else Glyph.InboxOutlined)
                }
                else LazyColumn(Modifier.weight(1f).fillMaxWidth().nestedScroll(connection),state=scroll,reverseLayout=!pending,
                    contentPadding=PaddingValues(start=16.dp,end=16.dp,top=top+6.dp,bottom=bottomSpace+systemBottom+4.dp+space),
                    verticalArrangement=Arrangement.spacedBy(12.dp,if(pending)Alignment.Top else Alignment.Bottom)) {
                    if(search && !pending) item(key="results") { ResultCount(visible.size) }
                    itemsIndexed(visible,key={_,m->m.num("id")}) { index,m ->
                        val id=m.num("id")
                        val active=id in selected || draft.reply?.num("id")==id
                        val stamp=m.num("created")
                        val older=visible.getOrNull(if(pending)index-1 else index+1)
                        fun toggle(){selected=if(id in selected)selected-id else selected+id}
                        Column {
                            if(older==null || dayOf(older.num("created"))!=dayOf(stamp)) {
                                Row(Modifier.fillMaxWidth().padding(start=4.dp,top=4.dp,bottom=12.dp),
                                    verticalAlignment=Alignment.CenterVertically, horizontalArrangement=Arrangement.spacedBy(12.dp)) {
                                    Text(dayLabel(stamp),color=palette.onSurfaceVariant,style=MaterialTheme.typography.labelLarge)
                                    HorizontalDivider(color=palette.outlineVariant.copy(alpha=.6f))
                                }
                            }
                            MessageCard(m,snapshot.mail,active,pending,snapshot.linked,selected.isNotEmpty(),
                                onClick={
                                    if(selected.isNotEmpty())toggle() else {
                                        if(!m.yes("read"))mark(setOf(id))
                                        if (globalSearch && !archived) {
                                            closeSearch()
                                            inbox.focus.value = id
                                        } else if(snapshot.linked && !archived && m.str("display")=="question") {
                                            if (!m.waiting()) draft.clear()
                                            else if (!draft.sending && draft.reply?.num("id") != id) {draft.clear();draft.reply=m}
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
                            if (message.str("peer_from").isNotBlank()) Box(Modifier.padding(bottom = 10.dp)) { PeerHeader(message, snapshot.mail) }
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
            // The list is reversed, so index zero is the newest message.
            val away by remember { derivedStateOf { scroll.firstVisibleItemIndex > 0 || scroll.firstVisibleItemScrollOffset > with(density) { 100.dp.toPx() } } }
            androidx.compose.animation.AnimatedVisibility(!pending && away && article == null && draft.reply == null && space == 0.dp,
                Modifier.align(Alignment.BottomCenter).padding(bottom = bottomSpace + systemBottom + 12.dp),
                enter = fadeIn(), exit = fadeOut()) {
                FilledTonalButton({ scope.launch { scroll.animateScrollToItem(0) } }) {
                    Icon(Glyph.ArrowDownward, null, Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(if (search) "回到末条" else "回到最新")
                }
            }
            if(space>0.dp) Row(Modifier.align(Alignment.BottomCenter).padding(bottom=bottomSpace+systemBottom)
                .fillMaxWidth().height(space),verticalAlignment=Alignment.CenterVertically,horizontalArrangement=Arrangement.Center){
                if(status=="正在刷新") CircularProgressIndicator(Modifier.size(15.dp),strokeWidth=2.dp)
                Text(status.ifEmpty {if(pull>=threshold)"松开刷新" else "上拉刷新"},Modifier.padding(horizontal=6.dp),fontSize=13.sp,maxLines=1)
            }
        }
        AnimatedVisibility(canSend, modifier=Modifier.align(Alignment.BottomCenter).navigationBarsPadding()
            .widthIn(max=648.dp).onSizeChanged { barHeight=with(density) { it.height.toDp() } },
            enter = fadeIn() + slideInVertically { it / 2 }, exit = fadeOut() + slideOutVertically { it / 2 }) {
            ComposeBar(inbox,snapshot,thread,draft,frame)
        }
    }
    if(showDate) {
        val days = remember(messages) { messages.map { dayOf(it.num("created")) }.toSet() }
        fun utc(day: LocalDate) = day.atStartOfDayIn(TimeZone.UTC).toEpochMilliseconds()
        val picker=rememberDatePickerState(
            initialSelectedDateMillis = (date ?: days.maxOrNull())?.let(::utc),
            selectableDates = remember(days) { object : SelectableDates {
                override fun isSelectableDate(utcTimeMillis: Long) =
                    Instant.fromEpochMilliseconds(utcTimeMillis).toLocalDateTime(TimeZone.UTC).date in days
            } })
        DatePickerDialog({showDate=false},confirmButton={TextButton({
            date=picker.selectedDateMillis?.let { Instant.fromEpochMilliseconds(it).toLocalDateTime(TimeZone.UTC).date }
            showDate=false
        }){Text("确定")}},dismissButton={TextButton({showDate=false;date=null}){Text("清除")}}) { DatePicker(picker) }
    }
    if(edit)GroupEditor(inbox,snapshot.mail.threads(),thread?.group,emptySet(),{edit=false}){edit=false;if(it.isBlank())back?.invoke()}
}

@Composable
private fun ResultCount(count: Int) {
    Row(Modifier.fillMaxWidth(), Arrangement.Center, Alignment.CenterVertically) {
        HorizontalDivider(Modifier.width(28.dp))
        Text("共 $count 条结果", Modifier.padding(horizontal = 12.dp),
            style = MaterialTheme.typography.labelMedium, color = palette.onSurfaceVariant)
        HorizontalDivider(Modifier.width(28.dp))
    }
}

@Composable
private fun Received(received: Boolean, color: Color = if (received) palette.primary else palette.onSurfaceVariant) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(if (received) Glyph.DoneAllRounded else Glyph.ScheduleRounded, null, Modifier.size(15.dp), color)
        Text(if (received) "已收到" else "待接收", Modifier.padding(start = 3.dp),
            style = MaterialTheme.typography.labelMedium, color = color)
    }
}

@Composable
private fun PeerHeader(m: Row, mail: Mail) {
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
                Text("发给", Modifier.padding(horizontal = 7.dp),
                    style = MaterialTheme.typography.labelMedium, color = palette.onSurfaceVariant)
                member(to, mail.recipientAvatar(m))
            }
        }
        Spacer(Modifier.width(6.dp))
        val received = m.yes("peer_received")
        TooltipBox(TooltipDefaults.rememberTooltipPositionProvider(TooltipAnchorPosition.Above), {
            PlainTooltip {
                Text(when {
                    to.isBlank() -> if (received) "其他群成员均已拉取这条消息" else "仍有群成员未拉取这条消息"
                    received -> "接收方已拉取这条消息"
                    else -> "等待接收方拉取这条消息"
                })
            }
        }, rememberTooltipState()) { Received(received) }
    }
}

@Composable
private fun MessageCard(m:Row,mail:Mail,active:Boolean,pending:Boolean,linked:Boolean,selecting:Boolean,onClick:()->Unit,onHold:()->Unit) {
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
        if (m.str("peer_from").isNotBlank()) PeerHeader(m, mail)
        else if (pending) Row(verticalAlignment=Alignment.CenterVertically,horizontalArrangement=Arrangement.spacedBy(8.dp)){
            Avatar(m.channel(), mail.avatar(m), 26.dp)
            Text(m.channel(),color=palette.primary,style=MaterialTheme.typography.labelLarge,
                fontWeight=FontWeight.SemiBold,maxLines=1,overflow=TextOverflow.Ellipsis)
        }
        Row(verticalAlignment=Alignment.CenterVertically) {
            if (selecting) Icon(if (active) Icons.Default.CheckCircle else Glyph.RadioUnchecked,
                if (active) "已选中" else "未选中", Modifier.padding(end=10.dp).size(22.dp),
                if (active) palette.primary else palette.outline)
            Text(m.str("peer_subject").ifEmpty { m.str("title") },Modifier.weight(1f).padding(end=10.dp),
                style=MaterialTheme.typography.titleMedium,fontWeight=FontWeight.SemiBold,maxLines=2,overflow=TextOverflow.Ellipsis)
            // Peer messages already carry this receipt in their header.
            if (owner && m.str("peer_from").isBlank()) Received(m.yes("peer_received"), palette.onSurfaceVariant)
            if(!m.yes("read") && !selecting) Box(Modifier.padding(start=6.dp).size(8.dp).background(palette.primary,CircleShape))
            Text(shortTime(m.num("created"),false),Modifier.padding(start=8.dp),style=MaterialTheme.typography.labelMedium,color=palette.onSurfaceVariant)
        }
        MessageExtras(m)
        Snippet(m, !pending)
        if(m.str("display")=="live")LinearProgressIndicator(progress={m.num("progress")/100f},modifier=Modifier.fillMaxWidth())
        val status = when {
            m.str("display") == "question" -> when {
                m.yes("answered") -> "已回复"
                !linked -> "历史问题"
                active && !selecting -> "正在回复"
                else -> "点击回复"
            }
            m.str("priority") == "urgent" -> "紧急"
            m.str("priority") == "high" -> "重要"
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
        QuotePreview(if (it.str("author") == "user") "我" else it.str("author"), it.str("text"))
    }
}
