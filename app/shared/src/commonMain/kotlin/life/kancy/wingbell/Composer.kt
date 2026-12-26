@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
package life.kancy.wingbell

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
import top.yukonga.miuix.kmp.blur.Backdrop
import top.yukonga.miuix.kmp.glass.GlassNavigationBarDefaults
import top.yukonga.miuix.kmp.glass.glassPanel
import top.yukonga.miuix.kmp.material.GlassShape
import kotlin.uuid.Uuid

private const val MAX_TEXT = 1000
// Allows a mention right after Chinese text without treating email addresses as mentions.
private val mentionSign = Regex("""(^|[^a-zA-Z0-9._%+\-])@""")

/** Drafts retain their nonce after a failed request so retrying never posts twice. */
internal class Draft {
    var text by mutableStateOf("")
    var quote by mutableStateOf<Row?>(null)
    var reply by mutableStateOf<Row?>(null)
    var mentions by mutableStateOf(mapOf<String, String>())
    var sending by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)
    private var last: Row? = null
    private var request: Row? = null

    fun payload(t: Thread): Row {
        val data = buildJsonObject {
            put("body", text.trim())
            t.group?.let { put("group_id", it.str("id")) }
            quote?.let { put("quote_id", it.num("id")) }
            if (mentions.isNotEmpty()) put("mentions", JsonArray(mentions.keys.map { JsonPrimitive(it) }))
        }
        if (data != last) {
            request = buildJsonObject {
                data.forEach { (key, value) -> put(key, value) }
                if (t.group == null) put("session_message_id", checkNotNull(t.latest).num("id"))
                put("idempotency_key", Uuid.random().toString())
            }
            last = data
        }
        return checkNotNull(request)
    }

    fun clear() {
        text = ""; reply = null; quote = null; mentions = emptyMap(); error = null; last = null; request = null
    }
}

@Composable
internal fun ComposeBar(inbox: Mailbox, snapshot: Snapshot, thread: Thread?, draft: Draft, frame: Backdrop) {
    val scope = rememberCoroutineScope()
    var picking by remember { mutableStateOf(false) }
    var typed by remember { mutableStateOf(false) }
    val question = draft.reply
    val members = if (question == null) thread?.group?.rows("members").orEmpty() else emptyList()
    fun submit() {
        if (draft.sending || draft.text.isBlank()) return
        if (members.isNotEmpty() && draft.mentions.isEmpty() && mentionSign.containsMatchIn(draft.text)) {
            draft.error = UiText.useMention
            return
        }
        draft.sending = true
        draft.error = null
        scope.launch {
            try {
                if (question != null) inbox.reply(question.num("id"), draft.text)
                else inbox.send(draft.payload(checkNotNull(thread)))
                draft.clear()
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                val status = (e as? ApiError)?.status
                draft.error = if (question != null) {
                    if (status in listOf(404, 409, 410)) UiText.expiredQuestion else UiText.sendFailed
                } else when (status) {
                    404 -> UiText.chatUnavailable
                    409 -> UiText.membersChanged
                    422 -> UiText.quoteUnavailable
                    else -> UiText.sendUnconfirmed
                }
            } finally {
                draft.sending = false
            }
        }
    }
    val dark = darkSurface
    val fieldColors = TextFieldDefaults.colors(
        focusedContainerColor = palette.surfaceContainerLowest.copy(alpha = if (dark) .64f else .57f),
        unfocusedContainerColor = palette.surfaceContainerLowest.copy(alpha = if (dark) .64f else .57f),
        disabledContainerColor = palette.surfaceContainerLowest.copy(alpha = .4f),
        focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent,
        disabledIndicatorColor = Color.Transparent
    )
    Column(
        Modifier.padding(horizontal = 14.dp, vertical = 8.dp).fillMaxWidth()
            .glassPanel(
                if (inbox.device.glass) frame else null, GlassShape(28.dp), shading = false,
                material = GlassNavigationBarDefaults.material(), stroke = GlassNavigationBarDefaults.stroke(),
                fallback = Modifier.clip(RoundedCornerShape(28.dp)).background(cardColor)
            ).padding(horizontal = 10.dp, vertical = 8.dp)
    ) {
        if (question != null) {
            Row(Modifier.padding(start = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.width(3.dp).height(17.dp).background(palette.primary, RoundedCornerShape(2.dp)))
                Text(
                    question.str("title"), Modifier.weight(1f).padding(start = 8.dp), maxLines = 1,
                    overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelLarge, color = palette.primary
                )
                IconButton({ draft.clear() }, enabled = !draft.sending) { Icon(Icons.Default.Close, UiText.closeReply, Modifier.size(20.dp)) }
            }
            val choices = question.choices()
            if (choices.isNotEmpty()) Row(
                Modifier.horizontalScroll(rememberScrollState()).padding(start = 6.dp, bottom = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                // A choice only fills the field; sending stays an explicit action.
                choices.forEach { choice ->
                    val selected = draft.text == choice
                    Text(
                        choice, Modifier.clip(CircleShape)
                            .background(if (selected) palette.primary else palette.primary.copy(alpha = if (dark) .16f else .09f))
                            .clickable(enabled = !draft.sending) { draft.text = choice }
                            .padding(horizontal = 14.dp, vertical = 8.dp),
                        color = if (selected) palette.onPrimary else palette.primary, style = MaterialTheme.typography.labelLarge
                    )
                }
            }
        }
        draft.quote?.let { quote ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f).padding(start = 6.dp)) {
                    QuotePreview(
                        if (quote.yes("from_user")) UiText.me else quote.str("peer_from").ifBlank { quote.channel() },
                        quote.str("body")
                    )
                }
                IconButton({ draft.quote = null }, enabled = !draft.sending) { Icon(Icons.Default.Close, UiText.cancelQuote, Modifier.size(20.dp)) }
            }
        }
        if (draft.mentions.isNotEmpty()) Row(
            Modifier.horizontalScroll(rememberScrollState()).padding(start = 6.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            draft.mentions.forEach { (ref, label) ->
                InputChip(
                    selected = true, onClick = { draft.mentions = draft.mentions - ref }, enabled = !draft.sending,
                    avatar = { Avatar(label, snapshot.mail.avatars.str(ref), 20.dp) },
                    label = { Text("@$label") }, trailingIcon = { Icon(Icons.Default.Close, UiText.removeMention, Modifier.size(16.dp)) }
                )
            }
        }
        Row(verticalAlignment = Alignment.Bottom) {
            if (members.isNotEmpty()) IconButton({ typed = false; picking = true }, enabled = !draft.sending) {
                Icon(Glyph.AlternateEmail, UiText.mention)
            }
            TextField(
                draft.text, { value ->
                    val next = value.take(MAX_TEXT)
                    if (members.isNotEmpty() && next.length == draft.text.length + 1 && next.endsWith("@") &&
                        mentionSign.containsMatchIn(next.takeLast(2))
                    ) {
                        typed = true
                        picking = true
                    }
                    draft.text = next
                    draft.error = null
                },
                Modifier.weight(1f), enabled = !draft.sending, shape = RoundedCornerShape(26.dp), colors = fieldColors,
                maxLines = if (question == null) 4 else 3,
                placeholder = { Text(if (question == null) UiText.messageHint else UiText.replyHint, maxLines = 1) }
            )
            val enabled = draft.text.isNotBlank() && !draft.sending
            FilledIconButton(
                ::submit, enabled = enabled, modifier = Modifier.padding(start = 8.dp, bottom = 3.dp).size(50.dp),
                colors = IconButtonDefaults.filledIconButtonColors(
                    palette.primary, palette.onPrimary,
                    disabledContainerColor = if (draft.sending) palette.primary else palette.onSurface.copy(alpha = .10f)
                )
            ) {
                if (draft.sending) CircularProgressIndicator(Modifier.size(20.dp), color = palette.onPrimary, strokeWidth = 2.dp)
                else Icon(Icons.AutoMirrored.Filled.Send, if (question == null) UiText.sendMessage else UiText.sendReply)
            }
        }
        draft.error?.let {
            Text(it, Modifier.padding(7.dp), color = palette.error, style = MaterialTheme.typography.bodySmall)
        }
    }
    if (picking) ModalBottomSheet({ picking = false }) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(start = 10.dp, end = 10.dp, bottom = 20.dp)) {
            ListItem({ Text(UiText.chooseMention) }, supportingContent = { Text(UiText.mentionVisibility) }, colors = sheetItem())
            members.forEach { member ->
                val ref = member.str("ref")
                val name = member.str("channel")
                ListItem(
                    { Text(name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    Modifier.clickable {
                        if (typed && draft.text.endsWith("@")) draft.text = draft.text.dropLast(1)
                        draft.mentions = draft.mentions + (ref to name)
                        draft.error = null
                        picking = false
                    },
                    leadingContent = { Avatar(name, snapshot.mail.avatars.str(ref), 40.dp) },
                    supportingContent = if (members.count { it.str("channel") == name } > 1) ({ Text(UiText.chatLabel(ref.takeLast(6))) }) else null,
                    trailingContent = { if (ref in draft.mentions) Icon(Icons.Default.Check, UiText.chosen) },
                    colors = sheetItem()
                )
            }
        }
    }
}

@Composable
internal fun sheetItem() = ListItemDefaults.colors(containerColor = Color.Transparent)

@Composable
internal fun QuotePreview(author: String, text: String) {
    Row(
        Modifier.fillMaxWidth().padding(vertical = 3.dp).height(IntrinsicSize.Min)
            .clip(RoundedCornerShape(8.dp)).background(palette.primary.copy(alpha = .08f))
    ) {
        Box(Modifier.width(3.dp).fillMaxHeight().background(palette.primary))
        Column(Modifier.padding(horizontal = 10.dp, vertical = 6.dp)) {
            Text(author, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelMedium, color = palette.primary)
            Text(text, maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall, color = palette.onSurfaceVariant)
        }
    }
}
