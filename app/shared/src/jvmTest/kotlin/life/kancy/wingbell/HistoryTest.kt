package life.kancy.wingbell

import androidx.sqlite.driver.bundled.BundledSQLiteDriver
import java.nio.file.Files
import kotlinx.serialization.json.*
import kotlin.test.*

class HistoryTest {
    private fun database(test: (String) -> Unit) {
        val file = Files.createTempFile("wingbell-history-", ".sqlite")
        try {
            test(file.toString())
            BundledSQLiteDriver().open(file.toString()).use { db ->
                db.prepare("PRAGMA integrity_check").use { assertTrue(it.step()); assertEquals("ok", it.getText(0)) }
            }
        } finally {
            Files.deleteIfExists(file)
        }
    }

    private val now = epoch()
    private fun message(id: Int, chat: String = "build", extra: JsonObjectBuilder.() -> Unit = {}) = buildJsonObject {
        put("id", id); put("channel", chat); put("title", "item $id"); put("body", "payload")
        put("created", now - 20000 + id); put("expires", now + 86400)
        extra()
    }
    private fun batch(rows: List<Row>) = buildJsonObject { put("messages", JsonArray(rows)) }

    @Test fun migrationIsAtomicAndRunsOnce() = database { path ->
        val old = Mail(
            items = listOf(message(1) { put("expires", 1); put("image_base64", "YWJj") }),
            cursor = 99L, pending = mapOf("1" to "read"), private = false,
            groups = listOf(buildJsonObject { put("id", "team") }),
            avatars = buildJsonObject { put("key", "rocket") }, avatarCursor = 72
        )
        History(path).use { store ->
            assertFails { store.restore { "{broken" } }
        }
        History(path).use { store ->
            val mail = store.restore { old.encode().toString() }
            assertEquals(1, mail.index.total)
            assertEquals(old.items, store.rows(listOf(1L)))
            assertEquals(old.copy(items = emptyList()).encode(), mail.copy(items = emptyList()).encode())
            assertNull(mail.threads().first { it.latest != null }.anchor)
        }
        History(path).use { store ->
            val mail = store.restore { error("legacy file read twice") }
            assertEquals(99, mail.cursor)
            assertEquals(1, store.rows(listOf(1L)).size)
            assertEquals(0, store.clear(mail).index.total)
        }
        History(path).use { store ->
            val cleared = store.restore { old.encode().toString() }
            assertEquals(old.groups, cleared.groups)
            assertEquals(old.pending, cleared.pending)
            assertEquals(old.cursor, cleared.cursor)
            val (merged, incoming) = store.merge(cleared, batch(listOf(message(1), message(100))))
            assertEquals(1, merged.index.total)
            assertEquals(listOf(100L), incoming.map { it.num("id") })
        }
    }

    @Test fun failedWriteRollsBackCursorAndMessages() = database { path ->
        History(path).use { it.restore { null } }
        BundledSQLiteDriver().open(path).use { db ->
            db.prepare("""CREATE TRIGGER disk_error BEFORE INSERT ON state
                BEGIN SELECT RAISE(ABORT, 'simulated write failure'); END""").use { it.step() }
        }
        History(path).use { store ->
            val mail = store.restore { null }
            assertFails { store.merge(mail, batch(listOf(message(1)))) }
            assertEquals(0, store.usage().messages)
        }
        BundledSQLiteDriver().open(path).use { db ->
            db.prepare("DROP TRIGGER disk_error").use { it.step() }
        }
        History(path).use { store ->
            val mail = store.restore { null }
            assertEquals(0L, mail.cursor)
            val (retry, incoming) = store.merge(mail, batch(listOf(message(1))))
            assertEquals(1, incoming.size)
            assertEquals("received", retry.pending["1"])
            assertTrue(store.merge(retry, batch(listOf(message(1)))).second.isEmpty())
        }
    }

    @Test fun largeHistoryKeepsOnlyPreviewsAndFetchesOlderPages() = database { path ->
        History(path).use { store ->
            var mail = store.restore { null }
            for (start in 1..10000 step 50) {
                val messages = (start until start + 50).map { id ->
                    message(id, if (id == 3) "quiet" else "build") {
                        if (id == 2) {
                            put("body", "Earlier 100% _ 锚点")
                            put("image_base64", "A".repeat(128 * 1024))
                            put("display", "question")
                        }
                    }
                }
                mail = store.merge(mail, batch(messages)).first
                mail = store.metadata(mail.copy(pending = emptyMap()))
            }
            assertEquals(10000, mail.index.total)
            assertTrue(mail.items.size <= 34)
            assertEquals(1, mail.index.questions)
            assertEquals(9999, mail.index.unread["channel/build"])
            assertEquals(2, mail.threads().size)
            val all = store.keys(HistoryFilter("channel/build"))
            assertEquals(10000L, all.first())
            assertEquals(1L, all.last())
            assertEquals(24, store.rows(all.takeLast(24)).size)
            assertEquals(128 * 1024, store.rows(listOf(2L)).single().str("image_base64").length)
            val oldDay = dayOf(now - 19998)
            assertTrue(oldDay in store.days(HistoryFilter()))
            assertEquals(listOf(2L), store.keys(HistoryFilter(query = "EARLIER 100% _ 锚点", day = oldDay)))
            assertEquals(listOf(2L), store.keys(HistoryFilter(pending = true)))
            val read = store.mark(mail, store.chatKeys(setOf("channel/build")), false, true)
            assertEquals(9999, read.pending.size)
            assertEquals(1, read.index.unread.values.sum())
            val (removed, token) = store.delete(read, all.toSet())
            assertEquals(1, removed.index.total)
            assertEquals(9999, store.undo(removed, token).second)
        }
        History(path).use { store ->
            val mail = store.restore { null }
            assertEquals(10000, mail.index.total)
            assertEquals(9999, mail.pending.size)
            assertTrue(store.rows(listOf(2L)).first().yes("read"))
            val size = store.usage().bytes
            store.clear(mail)
            assertTrue(store.usage().bytes < size)
        }
    }

    @Test fun delayedReceiptsAndTaskUpdatesReachOldPages() = database { path ->
        History(path).use { store ->
            val old = (1..610).map { id -> message(id) { put("from_user", true) } } +
                message(611) { put("task_id", "compile") } + (612..700).map { message(it) }
            var mail = store.restore { Mail(items = old, cursor = 700L).encode().toString() }
            val tracked = (1..3).flatMap {
                val ids = store.query(mail).substringAfter("peer_pending=").split(",")
                assertTrue(ids.size <= 300)
                ids
            }
            assertEquals((1..610).map(Int::toString), tracked)
            val change = batch(listOf(message(701) { put("task_id", "compile") }))
                .updated("peer_received_ids", JsonArray(listOf(JsonPrimitive(2))))
            mail = store.merge(mail, change).first
            assertTrue(store.rows(listOf(2L)).first().yes("peer_received"))
            assertTrue(store.rows(listOf(611L)).isEmpty())
            assertEquals(700, mail.index.total)
            store.delete(mail, setOf(2L))
        }
        History(path).use { store ->
            val mail = store.restore { null }
            assertEquals(699, mail.index.total)
            assertTrue(store.rows(listOf(2L)).isEmpty())
        }
    }
}
