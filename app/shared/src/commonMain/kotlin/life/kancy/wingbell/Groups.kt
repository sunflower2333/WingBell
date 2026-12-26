@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
package life.kancy.wingbell

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import kotlinx.coroutines.*
import kotlinx.serialization.json.*

private class Candidate(val name: String, val message: Long, val avatar: String)

/** The server derives membership from a delivered message, never from a display name. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun GroupEditor(inbox: Mailbox, threads: List<Thread>, group: Row?, initial: Set<String>, close: () -> Unit, done: (String) -> Unit) {
    val mail = inbox.current.mail
    val members = remember { group?.rows("members").orEmpty() }
    var checked by remember { mutableStateOf(members.map { "ref/" + it.str("ref") }.toSet() + initial) }
    val choices = remember {
        val all = buildMap {
            members.forEach { put("ref/" + it.str("ref"), Candidate(it.channel(), it.num("message_id"), mail.avatars.str(it.str("ref")))) }
            threads.forEach { thread ->
                if (!thread.key.startsWith("peer/") && thread.latest != null)
                    put(thread.key, Candidate(thread.name, thread.latest.num("id"), mail.avatar(thread.latest)))
            }
        }
        all.toList().sortedByDescending { it.first in checked }
    }
    val sources = remember { choices.toMap() }
    var name by remember { mutableStateOf(group?.str("name").orEmpty()) }
    var picture by remember { mutableStateOf<String?>(null) }
    var choosing by remember { mutableStateOf(false) }
    var dissolving by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    fun commit(delete: Boolean) {
        if (busy) return
        busy = true
        error = null
        scope.launch {
            try {
                val path = "/v1/peer-groups" + if (group == null) "" else "/" + group.str("id").segment()
                val body = if (delete) null else buildJsonObject {
                    put("name", name.trim())
                    picture?.let { if (it.startsWith("png:")) put("image_base64", it.drop(4)) else put("avatar", it) }
                    put("message_ids", JsonArray(checked.mapNotNull { key -> sources[key]?.let { JsonPrimitive(it.message) } }))
                }
                val result = inbox.call(if (delete) "DELETE" else if (group == null) "POST" else "PUT", path, body)
                // The group is already saved; a failed refresh is retried by the listener.
                try { inbox.sync() } catch (e: Exception) { if (e is CancellationException) throw e }
                done(if (delete) "" else "peer/" + result.jsonObject.str("id"))
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                error = when ((e as? ApiError)?.status) {
                    404 -> if (group == null) "服务器暂不支持群聊，请更新后端。" else "群聊已不存在，请刷新会话。"
                    400 -> "请从不同的 MCP 密钥各选一个有效会话。"
                    422 -> "无法保存头像，请换一张图片或使用预设头像。"
                    else -> "无法确认保存结果，请刷新会话后再试。"
                }
            } finally { busy = false }
        }
    }
    val avatar = picture.let { if (it == "initial") "group" else it } ?: group?.let(mail::groupAvatar) ?: "group"
    AlertDialog({ if (!busy) close() }, title = { Text(if (group == null) "创建群聊" else "管理群聊") }, text = {
        Column(Modifier.verticalScroll(rememberScrollState())) {
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).clickable(enabled = !busy) { choosing = true }.padding(vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Avatar(name, avatar, 42.dp)
                Text("群聊头像", Modifier.weight(1f).padding(start = 16.dp), style = MaterialTheme.typography.bodyLarge, color = palette.onSurface)
                Icon(Glyph.ChevronRight, null, Modifier.size(22.dp))
            }
            OutlinedTextField(name, { name = it.take(24) }, Modifier.fillMaxWidth().padding(top = 10.dp, bottom = 20.dp), enabled = !busy,
                singleLine = true, shape = RoundedCornerShape(16.dp), label = { Text("群聊名称") }, placeholder = { Text("例如，构建与审查") })
            Text("群成员 · 已选 ${checked.size}", style = MaterialTheme.typography.titleSmall, color = palette.onSurface)
            Text("每把 MCP 密钥选一个会话。成员可互发消息，你可以在群里查看。", Modifier.padding(vertical = 6.dp), style = MaterialTheme.typography.bodySmall)
            choices.forEach { (key, item) ->
                fun toggle() { error = null; checked = if (key in checked) checked - key else checked + key }
                Row(Modifier.fillMaxWidth().clickable(enabled = !busy) { toggle() }.padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Avatar(item.name, item.avatar, 36.dp)
                    Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                        Text(item.name, maxLines = 2, overflow = TextOverflow.Ellipsis, color = palette.onSurface)
                        if (choices.count { it.second.name == item.name } > 1)
                            Text("会话 · ${key.takeLast(6)}", style = MaterialTheme.typography.bodySmall)
                    }
                    Checkbox(key in checked, { toggle() }, enabled = !busy)
                }
            }
            if (group != null) TextButton({ dissolving = true }, enabled = !busy) { Text("解散群聊", color = palette.error) }
            error?.let { Text(it, color = palette.error, style = MaterialTheme.typography.bodySmall) }
        }
    }, confirmButton = {
        Button({ commit(false) }, enabled = !busy && name.isNotBlank() && checked.size >= 2) {
            Text(if (busy) "保存中…" else if (group == null) "创建" else "保存")
        }
    }, dismissButton = { TextButton(close, enabled = !busy) { Text("取消") } })
    if (dissolving) Confirm("解散群聊？", "成员将无法再通过此群互发消息。本机上的聊天记录会保留。", "确认解散", { dissolving = false }) {
        dissolving = false
        commit(true)
    }
    if (choosing) ModalBottomSheet({ choosing = false }) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, bottom = 24.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            Text("群聊头像", Modifier.padding(bottom = 16.dp), style = MaterialTheme.typography.titleMedium)
            FlowRow(horizontalArrangement = Arrangement.Center) {
                images.keys.filterNot { it == "group" }.forEach { id ->
                    IconButton({ picture = id; choosing = false }, Modifier.size(56.dp)) { Avatar(name, id, 40.dp) }
                }
            }
            ListItem({ Text("从相册选择") }, Modifier.clickable {
                choosing = false
                inbox.device.pickAvatar {
                    if (it == "") error = "无法读取图片，请重新选择。"
                    else if (it != null) { error = null; picture = "png:$it" }
                }
            }, leadingContent = { Icon(Glyph.PhotoLibraryOutlined, null) }, colors = sheetItem())
            ListItem({ Text("恢复默认头像") }, Modifier.clickable { picture = "initial"; choosing = false },
                leadingContent = { Icon(Glyph.GroupsRounded, null) }, colors = sheetItem())
        }
    }
}
