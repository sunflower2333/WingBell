package life.kancy.wingbell

import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first
import kotlinx.serialization.json.*
import kotlin.test.*
import kotlin.time.Duration.Companion.seconds

private const val ID = "aaaaaaaaaaaaaaaa"

private class FakeDevice : Device {
    var account = Account("https://example.org/", ID, "b".repeat(64), false, emptyList()).encode().toString()
    var mail: String? = null
    val shown = mutableListOf<Long>()
    val cancelled = mutableListOf<Long>()
    var cleared = false
    override val platform = "android"
    override val glass = false
    override val version = "0.1.5"
    override fun loadAccount() = account
    override fun saveAccount(value: String) { account = value }
    override fun loadMail(id: String) = mail
    override fun historyPath(id: String) = ":memory:"
    override fun removeLegacyMail(id: String) { mail = null }
    override fun preference(key: String): String? = null
    override fun setPreference(key: String, value: String) {}
    override fun open(url: String) = true
    override fun settings(kind: String) = true
    override fun scan(result: (String?) -> Unit) {}
    override fun pickAvatar(result: (String?) -> Unit) {}
    override fun qr(text: String): ByteArray? = null
    override fun notify(account: Account, mail: Mail, incoming: List<Row>) { shown += incoming.map { it.num("id") } }
    override fun cancel(account: Account, item: Row) { cancelled += item.num("id") }
    override fun clear() { cleared = true }
}

private class FakeGateway : Gateway {
    var offline = false
    var configureStatus = 0
    var sessions = 0
    var inbox: List<Row> = emptyList()
    var pickups: Row = emptyRow
    val calls = mutableListOf<String>()
    override suspend fun call(base: String, token: String, method: String, path: String, body: Row?): JsonElement {
        val name = "$method ${path.substringBefore('?')}"
        calls += name
        if (offline) error("offline")
        if (name == "PUT /v1/device" && configureStatus != 0) throw ApiError(configureStatus)
        if (name.endsWith("/pickups")) return pickups
        if (name != "GET /v1/messages") return emptyRow
        val after = Regex("after=(\\d+)").find(path)!!.groupValues[1].toLong()
        return buildJsonObject { put("messages", JsonArray(inbox.filter { it.num("id") > after })) }
    }
    override suspend fun listen(account: Account, hint: suspend () -> Unit) {
        if (offline) error("offline")
        sessions++
        hint()
        awaitCancellation()
    }
}

class MailboxTest {
    private val device = FakeDevice()
    private val gateway = FakeGateway()
    private val box = Mailbox(device, gateway, Dispatchers.Default.limitedParallelism(1))
    private fun message(id: Int, more: JsonObjectBuilder.() -> Unit = {}) = buildJsonObject {
        put("id", id); put("created", epoch()); put("expires", epoch() + 3600); put("title", "t"); put("body", "b"); more()
    }
    private suspend fun until(test: (Snapshot) -> Boolean) = withTimeout(10.seconds) { box.updates.first(test) }
    private fun check(block: suspend CoroutineScope.() -> Unit) = kotlinx.coroutines.test.runTest {
        withContext(Dispatchers.Default) {
            try { block() } finally { box.stop() }
        }
    }

    @Test fun failedRegistrationDoesNotBlockDelivery() = check {
        gateway.configureStatus = 500
        gateway.inbox = listOf(message(1))
        box.restore()
        until { it.online && it.mail.items.size == 1 }
        assertEquals(listOf(1L), device.shown)
    }
    @Test fun reportsRetryAndReconnectsAtOnce() = check {
        gateway.offline = true
        box.restore()
        until { it.retrying }
        assertFalse(box.current.online)
        gateway.offline = false
        box.reconnect()
        until { it.online && !it.retrying }
    }
    @Test fun replacesAStaleConnectionAfterANetworkChange() = check {
        box.restore()
        until { it.online }
        val before = gateway.sessions
        box.reconnect()
        until { it.online && gateway.sessions == before + 1 }
    }
    @Test fun exitStopsDeliveryUntilTheAppReturns() = check {
        box.restore()
        until { it.online }
        box.suspendDelivery()
        box.reconnect()
        box.wake()
        delay(100)
        assertFalse(box.current.online)
        assertFalse(box.current.retrying)
    }
    @Test fun answeringMarksTheQuestionAndRemovesItsNotification() = check {
        gateway.inbox = listOf(message(4) { put("display", "question") })
        box.restore()
        until { it.mail.items.any(Row::waiting) }
        box.reply(4, " 好 ")
        assertFalse(box.current.mail.items.single().waiting())
        assertEquals(listOf(4L), device.cancelled)
    }
    @Test fun undoReportsTasksReplacedInTheMeantime() = check {
        gateway.inbox = listOf(message(1), message(2) { put("task_id", "x"); put("channel", "a") })
        box.restore()
        until { it.mail.items.size == 2 }
        val removed = box.delete(setOf(1L, 2L))
        gateway.inbox += message(3) { put("task_id", "x"); put("channel", "a") }
        box.sync()
        assertEquals(1, box.undo(ID, removed))
        assertEquals(setOf(1L, 3L), box.current.mail.items.map { it.num("id") }.toSet())
    }
    @Test fun pickupRefreshUpdatesOnlyThisMessageWithoutReplayingIt() = check {
        gateway.inbox = listOf(message(1) { put("from_user", true); put("peer_thread", "g") })
        box.restore()
        until { it.mail.items.isNotEmpty() }
        val original = box.current.mail.items.single()
        gateway.pickups = buildJsonObject { put("complete", false); put("received", JsonArray(emptyList())) }
        val ready = CompletableDeferred<Unit>()
        val observed = async {
            val sizes = mutableListOf<Int>()
            box.watchPickups(original).collect {
                sizes.add(it.size)
                ready.complete(Unit)
            }
            sizes
        }
        withTimeout(10.seconds) { ready.await() }
        assertFalse(box.current.mail.items.single().yes("peer_received"))
        gateway.pickups = buildJsonObject {
            put("complete", true)
            put("received", JsonArray(listOf(buildJsonObject { put("channel", "Build"); put("ref", "a") })))
        }
        box.sync()
        val sizes = withTimeout(10.seconds) { observed.await() }
        assertEquals(0, sizes.first())
        assertEquals(1, sizes.last())
        assertTrue(box.current.mail.items.single().yes("peer_received"))
        assertEquals(1L, box.current.mail.cursor)
        assertTrue(device.shown.isEmpty())
        box.delete(setOf(1L))
        assertEquals("Build", box.watchPickups(original).first().single().str("channel"))
        assertEquals(0, box.current.mail.index.total)
    }

    @Test fun unlinkKeepsHistoryButDropsCredentialsAndNotifications() = check {
        gateway.inbox = listOf(message(2))
        box.restore()
        until { it.mail.items.isNotEmpty() }
        gateway.offline = true
        assertFails { box.unlink() }
        assertTrue(box.current.linked)
        assertFalse(device.cleared)
        box.unlink(localOnly = true)
        assertFalse(box.current.linked)
        assertTrue(device.cleared)
        assertEquals(1, box.current.mail.items.size)
        assertFalse(Account.parse(Json.parseToJsonElement(device.account).jsonObject).paired)
    }
}
