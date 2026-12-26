package life.kancy.wingbell

import io.ktor.client.*
import io.ktor.client.plugins.*
import io.ktor.client.plugins.websocket.*
import io.ktor.client.request.*
import io.ktor.client.statement.*
import io.ktor.http.*
import io.ktor.websocket.*
import kotlinx.serialization.json.*
import kotlin.time.Clock

typealias Row = JsonObject
val emptyRow = JsonObject(emptyMap())
fun Row.str(name: String) = (get(name) as? JsonPrimitive)?.contentOrNull.orEmpty()
fun Row.num(name: String) = str(name).toLongOrNull() ?: 0L
fun Row.yes(name: String) = str(name) == "true"
fun Row.rows(name: String) = (get(name) as? JsonArray)?.map { it.jsonObject }.orEmpty()
fun Row.updated(key: String, value: JsonElement) = JsonObject(this + (key to value))
fun epoch() = Clock.System.now().epochSeconds
fun baseUrl(input: String): String {
    val raw = input.trim()
    require(raw.length <= 512 && Regex("""https://(?:[a-zA-Z0-9._-]+|\[[0-9a-fA-F:]+])(?::[0-9]{1,5})?(?:/(?:[a-zA-Z0-9_-]+/)*)?""").matches(raw))
    val url = Url(raw)
    require(url.host.isNotBlank() && url.port in 1..65535)
    return raw.trimEnd('/')
}
// Pairing, persistence and reconnect all accept a directory URL.
internal fun pairingBase(input: String) = baseUrl(input) + "/"

fun Row.thread() = when {
    str("peer_thread").isNotEmpty() -> "peer/" + str("peer_thread")
    str("avatar_ref").isNotEmpty() -> "ref/" + str("avatar_ref")
    else -> "channel/" + str("channel").ifEmpty { "general" }
}
data class Account(val url: String, val id: String, val token: String, val admin: Boolean, val archives: List<Row>) {
    val paired get() = token.isNotEmpty()
    fun archive() = buildJsonObject { put("id", id); put("url", url) }
    fun encode() = buildJsonObject {
        put("id", id)
        put("url", url)
        if (paired) { put("token", token); put("admin", admin) }
        put("archives", JsonArray(archives))
    }
    override fun toString() = "Account(redacted)"
    companion object {
        fun parse(json: Row): Account {
            val id = json.str("id")
            val token = json.str("token")
            require(id.matches(Regex("[0-9a-f]{16}")))
            require(token.isEmpty() || token.matches(Regex("[0-9a-f]{64}")))
            val url = pairingBase(json.str("url"))
            return Account(url, id, token, token.isNotBlank() && json.yes("admin"), json.rows("archives"))
        }
    }
}
class ApiError(val status: Int) : Exception("HTTP $status")

interface Gateway {
    suspend fun call(base: String, token: String, method: String, path: String, body: Row? = null): JsonElement
    suspend fun listen(account: Account, hint: suspend () -> Unit)
}

class KtorGateway : Gateway {
    private val http = HttpClient {
        followRedirects = false
        install(HttpTimeout) {
            connectTimeoutMillis = 10000
            requestTimeoutMillis = 20000
        }
        install(WebSockets) { pingIntervalMillis = 25000 }
    }
    override suspend fun call(base: String, token: String, method: String, path: String, body: Row?): JsonElement {
        require(path.startsWith("/v1/") && !path.contains(".."))
        val response = http.request(baseUrl(base) + path) {
            this.method = HttpMethod.parse(method)
            if (token.isNotEmpty()) bearerAuth(token)
            if (body != null) {
                contentType(ContentType.Application.Json)
                setBody(body.toString())
            }
        }
        if (!response.status.isSuccess()) throw ApiError(response.status.value)
        val value = response.bodyAsText()
        return if (value.isBlank()) JsonNull else Json.parseToJsonElement(value)
    }
    override suspend fun listen(account: Account, hint: suspend () -> Unit) {
        http.webSocket(urlString = baseUrl(account.url).replaceFirst("https:", "wss:") + "/v1/live",
            request = { bearerAuth(account.token) }) {
            hint()
            for (frame in incoming) if (frame is Frame.Text || frame is Frame.Binary) hint()
        }
    }
}

data class Mail(
    val items: List<Row> = emptyList(),
    val groups: List<Row> = emptyList(),
    val avatars: Row = emptyRow,
    val cursor: Long = 0L,
    val avatarCursor: Long = 0L,
    val pending: Map<String, String> = emptyMap(),
    val private: Boolean = true,
    val index: HistoryIndex = HistoryIndex()
) {
    fun encode() = buildJsonObject {
        put("items", JsonArray(items))
        put("groups", JsonArray(groups))
        put("avatars", avatars)
        put("cursor", cursor)
        put("avatar_cursor", avatarCursor)
        put("private", private)
        put("pending", JsonObject(pending.mapValues { JsonPrimitive(it.value) }))
    }
    fun avatar(m: Row) = avatars.str(m.str("avatar_ref")).ifEmpty { m.str("avatar") }
    fun groupAvatar(group: Row) = avatar(group).takeUnless { it.isEmpty() || it == "initial" } ?: "group"
    fun recipientAvatar(message: Row): String {
        val ref = message.str("peer_to_ref").ifBlank {
            groups.firstOrNull { it.str("id") == message.str("peer_thread") }
                ?.rows("members")?.singleOrNull { it.str("channel") == message.str("peer_to") }
                ?.str("ref").orEmpty()
        }
        return avatars.str(ref).ifBlank { message.str("peer_to_avatar") }.ifBlank {
            if (ref.isBlank()) "" else items.firstOrNull { it.str("avatar_ref") == ref }?.str("avatar").orEmpty()
        }
    }

    fun query(ids: List<Long> = items.filter {
        (it.yes("from_user") || it.containsKey("peer_thread")) && !it.yes("peer_received")
    }.map { it.num("id") }): String {
        val waiting = ids.take(300).joinToString(",")
        return "/v1/messages?after=$cursor&avatar_after=$avatarCursor" + if (waiting.isEmpty()) "" else "&peer_pending=$waiting"
    }
    fun merge(page: Row, now: Long): Mail {
        val changed = page.rows("avatars")
        val refs = page["refs"] as? Row ?: emptyRow
        val receipts = (page["peer_received_ids"] as? JsonArray)?.map { it.jsonPrimitive.content }?.toSet().orEmpty()
        val list = items.map { original ->
            var row = original
            val id = row.str("id")
            if (id in receipts) row = row.updated("peer_received", JsonPrimitive(true))
            if (id in refs && "avatar_ref" !in row) row = row.updated("avatar_ref", refs.getValue(id))
            row
        }.toMutableList()
        val ack = pending.toMutableMap()
        var last = cursor
        for (msg in page.rows("messages")) {
            val id = msg.num("id")
            if (id <= last) continue
            last = id
            if (msg.num("expires") <= now) continue
            val task = msg.str("task_id")
            // Agents may share a channel name and task ID, so match the conversation.
            if (task.isNotEmpty()) list.removeAll { it.str("task_id") == task && it.thread() == msg.thread() }
            if (!msg.yes("from_user")) ack[id.toString()] = "received"
            list.add(0, if (msg.yes("from_user")) msg.updated("read", JsonPrimitive(true)) else msg)
        }
        return copy(
            items = list,
            groups = if (page["groups"] is JsonArray) page.rows("groups") else groups,
            avatars = JsonObject(avatars + changed.associate { it.str("ref") to it.getValue("avatar") }),
            avatarCursor = changed.lastOrNull()?.num("revision") ?: avatarCursor,
            cursor = last, pending = ack
        )
    }
    companion object {
        fun parse(row: Row): Mail {
            require(row["items"] is JsonArray && row["cursor"] != null)
            return Mail(row.rows("items"), row.rows("groups"), row["avatars"] as? Row ?: emptyRow,
                row.num("cursor"), row.num("avatar_cursor"),
                (row["pending"] as? Row)?.mapValues { it.value.jsonPrimitive.content }.orEmpty(),
                row.str("private") != "false")
        }
    }
}
