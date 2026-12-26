package life.kancy.wingbell

import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.*

interface Device {
    val platform: String
    val apkArch: String? get() = null
    val glass: Boolean
    val version: String
    val aboutVersion: String get() = version
    fun loadAccount(): String?
    fun saveAccount(value: String)
    fun loadMail(id: String): String?
    fun historyPath(id: String): String
    fun removeLegacyMail(id: String)
    fun preference(key: String): String?
    fun setPreference(key: String, value: String)
    fun languageChanged() {}
    fun onUiReady() {}
    /** Both return whether another app could be opened. */
    fun open(url: String): Boolean
    fun settings(kind: String): Boolean
    fun notify(account: Account, mail: Mail, incoming: List<Row>) {}
    fun cancel(account: Account, item: Row) {}
    fun dismissMessages(account: Account) {}
    /** Drops every notification and queued reply that belongs to the detached pairing. */
    fun clear() {}
    fun notificationsAllowed() = true
    fun scan(result: (String?) -> Unit)
    /** Returns null when cancelled and an empty string when the picture cannot be read. */
    fun pickAvatar(result: (String?) -> Unit)
    fun qr(text: String): ByteArray?
    fun tokens(): Map<String,String> = emptyMap()
    fun enablePush() {}
}

data class Snapshot(
    val ready: Boolean = false,
    val account: Account? = null,
    val mail: Mail = Mail(),
    val online: Boolean = false,
    /** A connection attempt failed, or a new one replaces a lost connection. */
    val retrying: Boolean = false,
    val revoked: Boolean = false,
    val problem: String? = null,
    val routes: List<String> = emptyList()
) {
    val linked get() = account?.paired == true && !revoked
    val admin get() = linked && account?.admin == true
}

fun failureMessage(e: Throwable) = when (e) {
    is ApiError -> when (e.status) {
        401 -> UiText.pairingExpired
        403 -> UiText.noPermission
        404 -> UiText.notFound
        409 -> UiText.stateChanged
        429 -> UiText.rateLimited
        else -> UiText.requestFailed(e.status)
    }
    is IllegalArgumentException -> UiText.checkInput
    else -> UiText.operationFailed
}

class Mailbox(
    val device: Device,
    private val gateway: Gateway = KtorGateway(),
    private val dispatcher: CoroutineDispatcher = Dispatchers.Main
) {
    private val scope = CoroutineScope(SupervisorJob() + dispatcher)
    private val write = Mutex()
    private val syncing = Mutex()
    private val state = MutableStateFlow(Snapshot())
    private val syncEvents = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    val updates = state.asStateFlow()
    val current get() = state.value
    private var listener: Job? = null
    val focus = MutableStateFlow<Long?>(null)

    private var history: History? = null
    private suspend fun load(a: Account, replace: Boolean = false) = withContext(Dispatchers.Default + NonCancellable) {
        val store = History(device.historyPath(a.id))
        try {
            val mail = store.restore { device.loadMail(a.id) }
            if (replace) device.saveAccount(a.encode().toString())
            // The schema version and migrated rows have both committed. Retrying cleanup is safe.
            runCatching { device.removeLegacyMail(a.id) }
            history?.close()
            history = store
            if (a.paired) mail else mail.copy(pending = emptyMap())
        } catch (e: Throwable) {
            store.close()
            throw e
        }
    }

    // Hold write through commit and state publication, even if the UI disappears mid-write.
    private suspend fun <T> change(block: History.(Mail) -> Pair<Mail, T>): T =
        withContext(Dispatchers.Default + NonCancellable) {
            val (mail, result) = checkNotNull(history).block(current.mail)
            state.update { it.copy(mail = mail) }
            result
        }

    internal suspend fun <T> read(block: History.() -> T): T = write.withLock {
        withContext(Dispatchers.Default) { checkNotNull(history).block() }
    }

    internal fun closeArchive() {
        check(!current.linked)
        scope.launch {
            write.withLock {
                history?.close()
                history = null
            }
            scope.cancel()
        }
    }

    suspend fun restore() {
        try {
            write.withLock {
                val a = device.loadAccount()?.let { Account.parse(Json.parseToJsonElement(it).jsonObject) }
                state.value = Snapshot(true, a, a?.let { load(it) } ?: Mail())
            }
            start()
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            state.value = Snapshot(problem = UiText.restoreFailed)
        }
    }

    suspend fun pair(url: String, code: String) {
        val base = pairingBase(url)
        require(Regex("[a-f0-9]{32}").matches(code.trim()))
        val replaced = write.withLock {
            val previous = current.account
            val grant = gateway.call(base, "", "POST", "/v1/pair", buildJsonObject {
                put("name", "WingBell"); put("platform", device.platform); put("code", code.trim())
            }).jsonObject
            val a = Account.parse(grant.updated("url", JsonPrimitive(base))).copy(
                archives = if (previous == null) emptyList() else
                    (listOfNotNull(previous.archive().takeIf { current.mail.items.isNotEmpty() }) + previous.archives).distinctBy { it.str("id") }
                        .filter { it.str("id") != grant.str("id") }
            )
            require(a.paired)
            val mail = load(a, replace = true)
            stop()
            val old = previous?.takeIf { current.linked && (it.url != a.url || it.id != a.id) }
            if (old != null) device.clear()
            focus.value = null
            state.value = Snapshot(true, a, mail)
            old
        }
        start()
        // Retire the old grant only after the replacement is durably stored.
        if (replaced != null) scope.launch {
            try {
                gateway.call(replaced.url, replaced.token, "DELETE", "/v1/device")
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                if (e !is ApiError || e.status != 401) {
                    state.update { it.copy(problem = UiText.pairedAgain) }
                }
            }
        }
    }

    suspend fun unlink(localOnly: Boolean = false) {
        write.withLock {
            val old = current.account ?: return
            if (!localOnly && current.linked) {
                try { request(old,"DELETE", "/v1/device") }
                catch (e: ApiError) { if (e.status != 401) throw e }
            }
            focus.value = null
            val next = old.copy(token = "", admin = false)
            device.saveAccount(next.encode().toString())
            stop()
            device.clear()
            state.value = Snapshot(true, next, current.mail.copy(pending = emptyMap()))
        }
    }
    fun dismissProblem() = state.update { it.copy(problem = null) }

    suspend fun archive(row: Row): Mailbox {
        val a = Account.parse(row)
        require(!a.paired && a.id != current.account?.id && row in current.account?.archives.orEmpty())
        return Mailbox(device, gateway, dispatcher).also { it.state.value = Snapshot(true, a, it.load(a)) }
    }

    fun start() {
        if (!current.linked || listener?.isActive == true) return
        val account = current.account ?: return
        listener = scope.launch {
            launch {
                var retry = 1000L
                while (isActive && current.linked && current.account?.id == account.id) {
                    try {
                        gateway.listen(account) {
                            retry = 1000L
                            if (current.account?.id == account.id) state.update { it.copy(online = true, retrying = false) }
                            sync()
                        }
                    } catch (e: Exception) { if (e is CancellationException) throw e }
                    if (current.account?.id == account.id) state.update { it.copy(online = false, retrying = true) }
                    delay(retry)
                    retry = (retry * 2).coerceAtMost(32000L)
                }
            }
            var registered = false
            var synced = false
            while (isActive && current.linked && current.account?.id == account.id) {
                try {
                    if (!registered) {
                        // Registration must not hold back message delivery when it fails.
                        try { configure(current.mail.private); registered = true }
                        catch (e: Exception) { if (e is CancellationException) throw e }
                    }
                    // The live connection reports changes; polling an idle inbox in the background costs power.
                    if (current.mail.index.nextExpiry <= epoch()) write.withLock {
                        if (current.account?.id == account.id) change { refreshExpiry(it) to Unit }
                    }
                    if (!synced || foreground || !current.online || current.mail.pending.isNotEmpty() ||
                        current.mail.index.live) sync()
                    synced = true
                    delay(60000)
                } catch (e: Exception) {
                    if (e is CancellationException) throw e
                    delay(5000)
                }
            }
        }
    }
    fun stop() {
        listener?.cancel()
        listener = null
        state.update { it.copy(online = false, retrying = false) }
    }
    internal val releases by lazy { AppUpdates(device) }

    // Set after the user exits from the delivery notification, until the app is opened again.
    private var suspended = false
    fun suspendDelivery() { suspended = true; stop() }

    private var foreground = false
    fun background() { foreground = false }
    fun resume() {
        suspended = false
        foreground = true
        scope.launch { releases.check() }
        if (current.retrying) reconnect() else wake()
    }
    /** Skips the remaining backoff, for example after the network returns. */
    fun reconnect() {
        if (suspended || !current.linked) return
        stop()
        state.update { it.copy(retrying = true) }
        start()
    }

    fun wake() {
        if (suspended || !current.linked) return
        start()
        scope.launch { try { sync() } catch (e: Exception) { if (e is CancellationException) throw e } }
    }
    private suspend fun request(a: Account, method: String, path: String, body: Row? = null): JsonElement {
        check(a.paired && current.linked && current.account?.id == a.id)
        return try {
            val result = gateway.call(a.url, a.token, method, path, body)
            check(current.account?.id == a.id && current.linked)
            result
        } catch (e: ApiError) {
            if (e.status == 401 && current.account?.id == a.id) state.update { it.copy(revoked = true, online = false) }
            throw e
        }
    }
    suspend fun call(method: String, path: String, body: Row? = null) =
        request(checkNotNull(current.account), method, path, body)

    private suspend fun persist(next: Mail) {
        if (current.mail == next) return
        change { metadata(next) to Unit }
    }
    suspend fun configure(hide: Boolean) {
        val a = current.account ?: return
        val config = request(a,"PUT", "/v1/device", buildJsonObject {
            put("private", hide)
            put("tokens", JsonObject(device.tokens().mapValues { JsonPrimitive(it.value) }))
        }).jsonObject
        write.withLock {
            if (!current.linked || current.account?.id != a.id) return
            val updated = a.copy(admin = config.yes("admin"))
            if (updated != current.account) device.saveAccount(updated.encode().toString())
            persist(current.mail.copy(private = hide))
            state.update { it.copy(account = updated, routes = (config["routes"] as? JsonArray)?.map { r -> r.jsonPrimitive.content }.orEmpty()) }
        }
    }
    suspend fun sync(): Unit = syncing.withLock outer@ {
        val a = current.account ?: return@outer
        if (!current.linked) return@outer
        do {
            val response = request(a, "GET", read { query(current.mail) })
            val page = if (response is JsonArray) buildJsonObject { put("messages", response) } else response.jsonObject
            write.withLock {
                if (current.account?.id != a.id || !current.linked) return@outer
                val incoming = change { merge(it, page) }
                if (incoming.isNotEmpty()) runCatching { device.notify(a, current.mail, incoming.reversed()) }
            }
            for (value in listOf("received","read")) {
                while (true) {
                    val ids = current.mail.pending.filterValues { it == value }.keys.take(100)
                    if (ids.isEmpty()) break
                    request(a,"POST", "/v1/ack", buildJsonObject {
                        put("ids", JsonArray(ids.map { JsonPrimitive(it.toLong()) }))
                        put("state", value)
                    })
                    write.withLock {
                        if (current.account?.id != a.id || !current.linked) return@outer
                        val mail = current.mail
                        persist(mail.copy(pending = mail.pending.filterNot { it.key in ids && it.value == value }))
                    }
                }
            }
        } while (page.rows("messages").size == 50 || page.yes("more_avatars"))
        syncEvents.tryEmit(Unit)
    }
    // Subscribe before the first request so a pickup during loading is not missed.
    // The popup owns collection. A completed list never needs another request.
    internal fun watchPickups(message: Row): Flow<List<Row>> =
        syncEvents.onSubscription { emit(Unit) }.conflate().transformWhile {
            val details = pickups(message)
            emit(details.rows("received"))
            !details.yes("complete")
        }

    private suspend fun pickups(message: Row): Row {
        val account = checkNotNull(current.account)
        val id = message.num("id")
        require(id > 0 && message.str("peer_thread").isNotBlank())
        val details = request(account, "GET", "/v1/messages/$id/pickups").jsonObject
        check(details["received"] is JsonArray)
        val members = details.rows("received")
        // Opening the popup may see the final pickup before the next sync hint.
        if (members.isNotEmpty() && details.yes("complete") && !message.yes("peer_received")) {
            write.withLock {
                if (current.linked && current.account?.id == account.id) {
                    val page = buildJsonObject { put("peer_received_ids", JsonArray(listOf(JsonPrimitive(id)))) }
                    change { merge(it, page) }
                }
            }
        }
        return details
    }

    suspend fun mark(ids: Set<Long>, answered: Boolean = false) {
        write.withLock {
            if (current.account == null || ids.isEmpty()) return
            change { mark(it, ids, answered, current.linked) to Unit }
        }
        wake()
    }
    internal suspend fun delete(ids: Set<Long>): Deletion = write.withLock {
        val a = checkNotNull(current.account)
        val tags = withContext(Dispatchers.Default) { checkNotNull(history).notificationTags(ids) }
        val deleted = change { delete(it, ids) }
        tags.forEach { runCatching { device.cancel(a, it) } }
        deleted
    }
    internal suspend fun undo(owner: String, deletion: Deletion): Int = write.withLock {
        if (owner != current.account?.id) return@withLock 0
        change { undo(it, deletion) }
    }
    internal suspend fun discard(owner: String, deletion: Deletion) = write.withLock {
        if (owner == current.account?.id) withContext(Dispatchers.Default) { history?.discard(deletion) }
    }

    internal suspend fun clearHistory(owner: String) = write.withLock {
        check(owner == current.account?.id)
        val account = checkNotNull(current.account)
        change { clear(it) to Unit }
        runCatching { device.dismissMessages(account) }
        Unit
    }

    internal suspend fun storage(owner: String, clear: Boolean = false): StorageUsage {
        if (owner == current.account?.id) {
            if (clear) clearHistory(owner)
            return read { usage() }
        }
        val record = current.account?.archives.orEmpty().first { it.str("id") == owner }
        val saved = archive(record)
        return try {
            if (clear) saved.change { clear(it) to Unit }
            saved.read { usage() }
        } finally { saved.closeArchive() }
    }
    suspend fun reply(id: Long, text: String) {
        val account = checkNotNull(current.account)
        val question = read { rows(listOf(id)).firstOrNull() }
        call("POST", "/v1/reply", buildJsonObject { put("id", id); put("text", text.trim()) })
        question?.let { device.cancel(account, it) }
        mark(setOf(id), true)
    }
    suspend fun send(body: Row) {
        call("POST", "/v1/compose", body)
        wake()
    }
}
