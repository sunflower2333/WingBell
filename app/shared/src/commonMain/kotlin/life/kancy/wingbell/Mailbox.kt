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
    fun saveMail(id: String, data: String)
    fun preference(key: String): String?
    fun setPreference(key: String, value: String)
    fun languageChanged() {}
    fun onUiReady() {}
    /** Both return whether another app could be opened. */
    fun open(url: String): Boolean
    fun settings(kind: String): Boolean
    fun notify(account: Account, mail: Mail, incoming: List<Row>) {}
    fun cancel(account: Account, item: Row) {}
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
    val updates = state.asStateFlow()
    val current get() = state.value
    private var listener: Job? = null
    val focus = MutableStateFlow<Long?>(null)

    private suspend fun load(a: Account): Mail = withContext(Dispatchers.Default) {
        val raw = device.loadMail(a.id) ?: return@withContext Mail()
        val mail = Mail.parse(Json.parseToJsonElement(raw).jsonObject)
        if (a.paired) mail.copy(items = mail.items.filter { it.num("expires") > epoch() })
        else mail.copy(pending = emptyMap())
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
            val mail = load(a)
            device.saveAccount(a.encode().toString())
            stop()
            val old = previous?.takeIf { current.linked && (it.url != a.url || it.id != a.id) }
            old?.let { account -> current.mail.items.forEach { runCatching { device.cancel(account, it) } } }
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
        return Mailbox(device, gateway, dispatcher).also { it.state.value = Snapshot(true, a, load(a)) }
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
                    if (!synced || foreground || !current.online || current.mail.pending.isNotEmpty() ||
                        current.mail.items.any { it.str("display") == "live" }) sync()
                    else prune()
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

    private suspend fun persist(a: Account, next: Mail) {
        if (current.mail == next) return
        withContext(Dispatchers.Default) { device.saveMail(a.id, next.encode().toString()) }
        state.update { it.copy(mail = next) }
    }
    private suspend fun prune() = write.withLock {
        val a = current.account ?: return@withLock
        if (current.linked) persist(a, current.mail.copy(items = current.mail.items.filter { it.num("expires") > epoch() }))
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
            persist(a, current.mail.copy(private = hide))
            state.update { it.copy(account = updated, routes = (config["routes"] as? JsonArray)?.map { r -> r.jsonPrimitive.content }.orEmpty()) }
        }
    }
    suspend fun sync(): Unit = syncing.withLock outer@ {
        val a = current.account ?: return@outer
        if (!current.linked) return@outer
        do {
            val response = request(a, "GET", current.mail.query())
            val page = if (response is JsonArray) buildJsonObject { put("messages", response) } else response.jsonObject
            write.withLock {
                if (current.account?.id != a.id || !current.linked) return@outer
                val before = current.mail
                val next = before.merge(page, epoch())
                persist(a, next)
                val incoming = next.items.filter { it.num("id") > before.cursor && !it.yes("from_user") }
                if (incoming.isNotEmpty()) runCatching { device.notify(a, next, incoming.reversed()) }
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
                        persist(a, mail.copy(pending = mail.pending.filterNot { it.key in ids && it.value == value }))
                    }
                }
            }
        } while (page.rows("messages").size == 50 || page.yes("more_avatars"))
    }
    suspend fun mark(ids: Set<Long>, answered: Boolean = false) {
        write.withLock {
            val a = current.account ?: return
            val mail = current.mail
            val ack = mail.pending.toMutableMap()
            val items = mail.items.map {
                if (it.num("id") !in ids || (it.yes("read") && !answered)) it else {
                    if (current.linked) ack[it.str("id")] = "read"
                    val read = it.updated("read", JsonPrimitive(true))
                    if (answered) read.updated("answered", JsonPrimitive(true)) else read
                }
            }
            persist(a, mail.copy(items = items, pending = ack))
        }
        wake()
    }
    suspend fun delete(ids: Set<Long>): List<Row> = write.withLock {
        val a = current.account ?: return@withLock emptyList()
        val mail = current.mail
        val (removed, keep) = mail.items.partition { it.num("id") in ids }
        persist(a, mail.copy(items = keep))
        removed.forEach { device.cancel(a, it) }
        removed
    }
    /** Returns how many rows came back; expired rows and replaced tasks stay deleted. */
    suspend fun undo(owner: String, rows: List<Row>): Int = write.withLock {
        val a = current.account ?: return@withLock rows.size
        if (owner != a.id) return@withLock rows.size
        val mail = current.mail
        val eligible = rows.filter { m ->
            (!a.paired || m.num("expires") > epoch()) && (m.str("task_id").isEmpty() || mail.items.none {
                it.thread() == m.thread() && it.str("task_id") == m.str("task_id")
            })
        }
        persist(a, mail.copy(items = (mail.items + eligible).distinctBy { it.str("id") }.sortedByDescending { it.num("id") }.take(300)))
        eligible.size
    }
    suspend fun reply(id: Long, text: String) {
        val account = checkNotNull(current.account)
        val question = current.mail.items.firstOrNull { it.num("id") == id }
        call("POST", "/v1/reply", buildJsonObject { put("id", id); put("text", text.trim()) })
        question?.let { device.cancel(account, it) }
        mark(setOf(id), true)
    }
    suspend fun send(body: Row) {
        call("POST", "/v1/compose", body)
        wake()
    }
}
