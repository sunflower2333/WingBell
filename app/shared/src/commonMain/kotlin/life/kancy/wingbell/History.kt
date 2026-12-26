package life.kancy.wingbell

import androidx.sqlite.SQLiteConnection
import androidx.sqlite.SQLiteStatement
import androidx.sqlite.driver.bundled.BundledSQLiteDriver
import kotlinx.datetime.*
import kotlinx.serialization.json.*

data class HistoryIndex(
    val revision: Long = 0,
    val total: Int = 0,
    val counts: Map<String, Int> = emptyMap(),
    val unread: Map<String, Int> = emptyMap(),
    val questions: Int = 0,
    val live: Boolean = false,
    val anchors: Map<String, Long> = emptyMap(),
    val nextExpiry: Long = Long.MAX_VALUE
)

internal data class StorageUsage(val messages: Int, val bytes: Long)
internal data class Deletion(val token: Long, val size: Int)
internal data class HistoryFilter(
    val chat: String? = null, val pending: Boolean = false, val query: String = "",
    val day: LocalDate? = null, val defaultName: String = UiText.defaultChat
)

private fun SQLiteConnection.runSql(sql: String, vararg args: Any) {
    prepare(sql).use { it.bind(args); it.step() }
}

private fun SQLiteStatement.bind(args: Array<out Any>) {
    args.forEachIndexed { i, value ->
        when (value) {
            is String -> bindText(i + 1, value)
            is Long -> bindLong(i + 1, value)
            is Boolean -> bindBoolean(i + 1, value)
            else -> error("Unsupported SQL parameter")
        }
    }
}

private inline fun SQLiteConnection.scan(sql: String, vararg args: Any, read: SQLiteStatement.() -> Unit) {
    prepare(sql).use { stmt ->
        stmt.bind(args)
        while (stmt.step()) stmt.read()
    }
}

private fun SQLiteConnection.number(sql: String, vararg args: Any): Long {
    var result = 0L
    scan(sql, *args) { result = getLong(0) }
    return result
}

private fun SQLiteStatement.message(): Row {
    val row = Json.parseToJsonElement(getText(0)).jsonObject
    return if (!getBoolean(1) && !row.yes("read")) row.updated("read", JsonPrimitive(true)) else row
}

// A connection belongs to exactly one pairing. Mailbox serializes all access off the UI thread.
internal class History(path: String) : AutoCloseable {
    private val db = BundledSQLiteDriver().open(path)
    private var revision = 0L
    private var trash = 0L
    private var receiptCursor = 0L

    override fun close() = db.close()

    private inline fun <T> transaction(block: () -> T): T {
        db.runSql("BEGIN IMMEDIATE")
        try {
            val result = block()
            db.runSql("COMMIT")
            return result
        } catch (failure: Throwable) {
            runCatching { db.runSql("ROLLBACK") }
            throw failure
        }
    }

    fun restore(legacy: () -> String?): Mail {
        db.runSql("PRAGMA busy_timeout=5000")
        db.runSql("PRAGMA synchronous=FULL")
        db.runSql("PRAGMA secure_delete=ON")
        val version = db.number("PRAGMA user_version")
        check(version in 0L..1L)
        if (version == 0L) {
            db.runSql("PRAGMA auto_vacuum=FULL")
            transaction {
                db.runSql("CREATE TABLE state(id INTEGER PRIMARY KEY, value TEXT NOT NULL)")
                db.runSql("""CREATE TABLE messages(
                    id INTEGER PRIMARY KEY, chat TEXT NOT NULL, created INTEGER NOT NULL, expires INTEGER NOT NULL,
                    task TEXT NOT NULL, unread INTEGER NOT NULL, question INTEGER NOT NULL, live INTEGER NOT NULL,
                    tracking INTEGER NOT NULL, general INTEGER NOT NULL, searchable TEXT NOT NULL,
                    payload TEXT NOT NULL, trash INTEGER NOT NULL DEFAULT 0)""")
                db.runSql("CREATE INDEX timeline ON messages(chat,created DESC,id DESC) WHERE trash=0")
                db.runSql("CREATE INDEX recent ON messages(created DESC,id DESC) WHERE trash=0")
                db.runSql("CREATE INDEX summary ON messages(chat,unread,expires,question,live) WHERE trash=0")
                db.runSql("CREATE INDEX questions ON messages(expires) WHERE question=1 AND trash=0")
                db.runSql("CREATE INDEX receipts ON messages(id) WHERE tracking=1 AND trash=0")
                db.runSql("CREATE INDEX deleted ON messages(trash) WHERE trash<>0")
                db.runSql("CREATE UNIQUE INDEX tasks ON messages(chat,task) WHERE task<>''")
                val old = legacy()?.let { Mail.parse(Json.parseToJsonElement(it).jsonObject) } ?: Mail()
                old.items.sortedBy { it.num("id") }.forEach(::put)
                save(old, saveAvatars = true)
                db.runSql("PRAGMA user_version=1")
            }
        }
        // An interrupted undo countdown must never resurrect a local deletion.
        db.runSql("DELETE FROM messages WHERE trash<>0")
        val state = db.prepare("SELECT value FROM state WHERE id=1").use {
            check(it.step())
            Mail.parse(Json.parseToJsonElement(it.getText(0)).jsonObject)
        }
        val avatars = db.prepare("SELECT value FROM state WHERE id=2").use {
            check(it.step())
            Json.parseToJsonElement(it.getText(0)).jsonObject
        }
        return snapshot(state.copy(avatars = avatars))
    }

    private fun put(m: Row) {
        require(m.num("id") > 0)
        val tracking = (m.yes("from_user") || "peer_thread" in m) && !m.yes("peer_received")
        db.runSql("""INSERT OR REPLACE INTO messages
            (id,chat,created,expires,task,unread,question,live,tracking,general,searchable,payload)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?)""",
            m.num("id"), m.thread(), m.num("created"), m.num("expires"), m.str("task_id"), !m.yes("read"),
            m.str("display") == "question" && !m.yes("answered"), m.str("display") == "live",
            tracking, m.str("channel").isBlank() || m.str("channel") == "general",
            searchFields.joinToString("\n") { m.str(it).lowercase() }, m.toString())
    }

    private fun save(mail: Mail, saveAvatars: Boolean = false) {
        // Acknowledging a batch must not rewrite every custom avatar.
        val state = mail.copy(items = emptyList(), avatars = emptyRow)
        db.runSql("INSERT OR REPLACE INTO state VALUES(1,?)", state.encode().toString())
        if (saveAvatars) db.runSql("INSERT OR REPLACE INTO state VALUES(2,?)", mail.avatars.toString())
    }

    fun metadata(mail: Mail): Mail = transaction { save(mail); mail }

    // Keep only conversation heads and a small recent window in the shared snapshot.
    // An inline image is fetched by the message viewport, never by the conversation list.
    private fun snapshot(mail: Mail): Mail {
        val unread = mutableMapOf<String, Int>()
        val counts = mutableMapOf<String, Int>()
        val anchors = mutableMapOf<String, Long>()
        val heads = mutableSetOf<Long>()
        var total = 0
        var pending = 0
        var live = false
        var nextExpiry = Long.MAX_VALUE
        val stamp = epoch()
        db.scan("""SELECT chat, count(*), sum(unread), max(id), max(CASE WHEN expires>? THEN id END),
            sum(question AND expires>?), max(live AND expires>?), min(CASE WHEN expires>? THEN expires END)
            FROM messages INDEXED BY summary WHERE trash=0 GROUP BY chat""",
            stamp, stamp, stamp, stamp) {
            val key = getText(0)
            total += getInt(1)
            counts[key] = getInt(1)
            unread[key] = getInt(2)
            heads.add(getLong(3))
            if (!isNull(4)) anchors[key] = getLong(4)
            pending += getInt(5)
            live = live || getBoolean(6)
            if (!isNull(7)) nextExpiry = minOf(nextExpiry, getLong(7))
        }
        db.scan("SELECT id FROM messages WHERE trash=0 ORDER BY id DESC LIMIT 32") { heads.add(getLong(0)) }
        val rows = rows(heads, preview = true).sortedByDescending { it.num("id") }
        return mail.copy(items = rows, index = HistoryIndex(++revision, total, counts, unread, pending, live, anchors, nextExpiry))
    }

    fun refreshExpiry(mail: Mail): Mail = if (mail.index.nextExpiry <= epoch()) snapshot(mail) else mail

    fun query(mail: Mail): String {
        val ids = mutableListOf<Long>()
        fun batch(after: Long) {
            db.scan("""SELECT id FROM messages WHERE tracking=1 AND trash=0 AND expires>? AND id>?
                ORDER BY id LIMIT 300""", epoch(), after) { ids.add(getLong(0)) }
        }
        batch(receiptCursor)
        if (ids.isEmpty() && receiptCursor != 0L) batch(0L)
        receiptCursor = if (ids.size == 300) ids.last() else 0L
        return mail.query(ids)
    }

    // Receipt and reference updates can point to a message outside the current page.
    fun merge(before: Mail, page: Row): Pair<Mail, List<Row>> {
        val affected = (page["refs"] as? Row)?.keys.orEmpty().map { it.toLong() } +
            (page["peer_received_ids"] as? JsonArray).orEmpty().map { it.jsonPrimitive.long }
        val base = before.copy(items = rows(affected.toSet()))
        val next = base.merge(page, epoch())
        if (base == next) return refreshExpiry(before) to emptyList()
        return transaction {
            next.items.asReversed().forEach(::put)
            save(next, saveAvatars = next.avatars != before.avatars)
            snapshot(next) to next.items.filter { it.num("id") > before.cursor && !it.yes("from_user") }
        }
    }

    fun rows(ids: Collection<Long>, preview: Boolean = false): List<Row> = buildList {
        val column = if (preview) "json_remove(payload,'$.image_base64')" else "payload"
        ids.chunked(128).forEach { part ->
            db.scan("SELECT $column,unread FROM messages WHERE trash=0 AND id IN (${part.joinToString()})") {
                add(message())
            }
        }
    }

    private fun scanFilter(filter: HistoryFilter, column: String, consume: (Long) -> Unit) {
        val args = mutableListOf<Any>()
        val sql = buildString {
            append("SELECT $column FROM messages WHERE trash=0")
            filter.chat?.let { append(" AND chat=?"); args.add(it) }
            if (filter.pending) { append(" AND question=1 AND expires>?"); args.add(epoch()) }
            if (filter.query.isNotBlank()) {
                val term = filter.query.trim().lowercase()
                append(" AND (instr(searchable,?)>0 OR (general=1 AND ?))")
                args.add(term)
                args.add(filter.defaultName.lowercase().contains(term))
            }
            filter.day?.let {
                val zone = TimeZone.currentSystemDefault()
                append(" AND created>=? AND created<?")
                args.add(it.atStartOfDayIn(zone).epochSeconds)
                args.add(it.plus(1, DateTimeUnit.DAY).atStartOfDayIn(zone).epochSeconds)
            }
            append(" ORDER BY created DESC,id DESC")
        }
        db.scan(sql, *args.toTypedArray()) { consume(getLong(0)) }
    }

    // Only lightweight keys for the open view. Bodies and images are fetched in pages.
    fun keys(filter: HistoryFilter): List<Long> = buildList { scanFilter(filter, "id") { add(it) } }
    fun chatKeys(chats: Set<String>): Set<Long> = buildSet {
        for (chat in chats) db.scan("SELECT id FROM messages WHERE trash=0 AND chat=?", chat) { add(getLong(0)) }
    }

    fun notificationTags(ids: Set<Long>): List<Row> = buildList {
        ids.chunked(256).forEach { part ->
            db.scan("""SELECT id,task,chat FROM messages WHERE trash=0 AND expires>? AND id IN (${part.joinToString()})""", epoch()) {
                val id = getLong(0)
                val task = getText(1)
                val chat = getText(2)
                add(buildJsonObject {
                    put("id", id)
                    put("task_id", task)
                    val field = when (chat.substringBefore('/')) {
                        "ref" -> "avatar_ref"
                        "peer" -> "peer_thread"
                        else -> "channel"
                    }
                    put(field, chat.substringAfter('/'))
                })
            }
        }
    }
    fun days(filter: HistoryFilter): Set<LocalDate> = buildSet {
        scanFilter(filter, "created") { add(dayOf(it)) }
    }

    fun mark(mail: Mail, ids: Set<Long>, answered: Boolean, linked: Boolean): Mail = transaction {
        val pending = mail.pending.toMutableMap()
        for (part in ids.chunked(256)) {
            val where = "trash=0 AND id IN (${part.joinToString()})"
            if (linked) db.scan("SELECT id FROM messages WHERE $where AND unread=1 AND expires>?", epoch()) {
                pending[getLong(0).toString()] = "read"
            }
            db.runSql("UPDATE messages SET unread=0 WHERE $where AND unread=1")
        }
        if (answered) rows(ids).forEach { put(it.updated("answered", JsonPrimitive(true))) }
        val next = mail.copy(pending = pending)
        if (next.pending != mail.pending) save(next)
        snapshot(next)
    }

    fun delete(mail: Mail, ids: Set<Long>): Pair<Mail, Deletion> = transaction {
        val token = ++trash
        var count = 0
        ids.chunked(256).forEach { part ->
            db.runSql("UPDATE messages SET trash=? WHERE trash=0 AND id IN (${part.joinToString()})", token)
            count += db.number("SELECT changes()").toInt()
        }
        snapshot(mail) to Deletion(token, count)
    }

    fun undo(mail: Mail, deletion: Deletion): Pair<Mail, Int> = transaction {
        db.runSql("UPDATE messages SET trash=0 WHERE trash=?", deletion.token)
        val count = db.number("SELECT changes()").toInt()
        snapshot(mail) to count
    }

    fun discard(deletion: Deletion) = db.runSql("DELETE FROM messages WHERE trash=?", deletion.token)
    fun usage() = StorageUsage(db.number("SELECT count(*) FROM messages WHERE trash=0").toInt(),
        db.number("PRAGMA page_count") * db.number("PRAGMA page_size"))

    fun clear(mail: Mail): Mail = transaction {
        db.runSql("DELETE FROM messages")
        // Keep cursors, acknowledgements, privacy settings and group membership.
        snapshot(mail)
    }
}
