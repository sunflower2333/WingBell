package life.kancy.wingbell

import kotlin.test.*
import kotlinx.serialization.json.*

class ProtocolTest {
    private fun row(text:String)=Json.parseToJsonElement(text).jsonObject
    private fun message(id:Int,more:String="")=row("""{"id":$id,"created":$id,"expires":1234,"channel":"Agent"$more}""")
    private fun page(vararg rows:Row)=buildJsonObject { put("messages",JsonArray(rows.toList())) }

    @Test fun updatesAcceptOnlyOfficialStableReleases() {
        assertEquals("0.1.6", releaseTag("$PROJECT/releases/tag/v0.1.6"))
        assertNull(releaseTag("https://example.com/releases/tag/v0.1.6"))
        assertNull(releaseTag("$PROJECT/releases/tag/v0.1.6-rc.1"))
        assertTrue(newerVersion("0.1.5-123abcd-dirty", "0.1.10"))
        assertFalse(newerVersion("0.1.5-123abcd", "0.1.5"))
        assertFalse(newerVersion("0.2.0", "0.1.11"))
    }
    @Test fun preservesReverseProxyPath(){
        assertEquals("https://example.org:8080/a/b",baseUrl("https://example.org:8080/a/b/"))
        assertEquals("https://example.org",baseUrl("https://example.org"))
        for(bad in listOf("http://host","https://user@host","https://host/a","https://host/../","https://host/a%2F/","https://host/#a","https://host//"))
            assertFails { baseUrl(bad) }
    }
    @Test fun pairingAndReconnectPreserveDirectoryUrl() {
        val input = "https://example.org:8443/a/b/"
        val base = pairingBase(input)
        assertEquals(input + "v1/pair", baseUrl(base) + "/v1/pair")
        val grant = buildJsonObject { put("id", "b".repeat(16)); put("url", base) }
        val restored = Account.parse(Account.parse(grant).encode())
        assertEquals(input, restored.url)
        assertEquals(input + "v1/live", baseUrl(restored.url) + "/v1/live")
    }
    @Test fun partitionByGroupAndSession(){
        val m=message(5, ""","avatar_ref":"a"""")
        val n=message(6, ""","avatar_ref":"b"""")
        val g=message(7, ""","avatar_ref":"b","peer_thread":"a"""")
        assertEquals(listOf("peer/a","ref/b","ref/a"),Mail(listOf(m,n,g)).threads().map{it.key})
    }
    @Test fun retainZeroMessageGroups(){
        val mail=Mail().merge(row("""{"groups":[{"id":"a","name":"组","created":33}],"messages":[]}"""),100)
        assertEquals("组",mail.threads().single().name)
        assertNull(mail.threads().single().latest)
    }
    @Test fun ownerBroadcastNeverSendsReceiptToSelf(){
        val post=message(33, ""","from_user":true,"peer_thread":"a"""")
        val merged=Mail().merge(page(post),100)
        assertTrue(merged.items.single().yes("read"))
        assertTrue(merged.pending.isEmpty())
        assertTrue("peer_pending=33" in merged.query())
        val receipt=merged.merge(row("""{"messages":[],"peer_received_ids":[33]}"""),100)
        assertTrue(receipt.items.single().yes("peer_received"))
        assertFalse("peer_pending" in receipt.query())
    }
    @Test fun preservesReadReceiptsAndDeletionAcrossSync(){
        val base=Mail(cursor=3,pending=mapOf("3" to "read"))
        val next=base.merge(page(message(3),message(5)),100)
        assertEquals(listOf(5L),next.items.map {it.num("id")})
        assertEquals(mapOf("3" to "read","5" to "received"),next.pending)
        assertEquals(next,Mail.parse(next.encode()))
    }
    @Test fun handlesLiveTaskReplacements(){
        val task=""","task_id":"test""""
        val result=Mail().merge(page(message(3,task),message(4),message(5,task)),100)
        assertEquals(listOf(5L,4L),result.items.map {it.num("id")})
        assertEquals(5L,result.cursor)
    }
    @Test fun tasksOfDifferentAgentsNeverReplaceEachOther(){
        fun task(ref:String,more:String="")=""","task_id":"deploy","avatar_ref":"$ref"$more"""
        val group=""","peer_thread":"g""""
        val result=Mail().merge(page(message(1,task("a")),message(2,task("b")),message(3,task("a",group)),message(4,task("a"))),100)
        assertEquals(listOf(4L,3L,2L),result.items.map {it.num("id")})
    }
    @Test fun importsLegacyEnvelopeWithoutLosingFields(){
        val old=Mail.parse(row("""{"cursor":4,"pending":{},"items":[{"id":4,"expires":1234,"body":"hi","custom":7}],"private":false}"""))
        val refreshed=old.merge(row("""{"messages":[],"avatars":[{"ref":"foo","revision":10,"avatar":"fox"}],"refs":{"4":"foo"}}"""),100)
        assertFalse(refreshed.private)
        assertEquals("fox",refreshed.avatar(refreshed.items.single()))
        assertEquals(7L,refreshed.items.single().num("custom"))
        assertEquals(10L,refreshed.avatarCursor)
    }
    @Test fun discardedExpiredMessagesAdvanceCursor(){
        val next=Mail().merge(page(message(7)),1500)
        assertTrue(next.items.isEmpty())
        assertEquals(7L,next.cursor)
    }
    @Test fun rejectsInvalidArchiveFileName(){
        assertFails {Account.parse(row("""{"id":"../../x","url":"https://example.org"}"""))}
    }
    @Test fun previewsAreCompactAndPreserveInlineImagePosition() {
        val source = "## 完成\n\n> **状态**\n- `build`\n![预览](cid:image)\n\n下一行"
        assertEquals("完成\n状态\n• build\n[Image] 预览\n下一行", messagePreview(source))
    }
    @Test fun mediaIsHttpsOnlyAndLinksExcludeCredentials() {
        assertNotNull(webAddress("http://example.org/page"))
        assertNotNull(webAddress("https://example.org/a.png", image = true))
        assertNull(webAddress("http://example.org/a.png", image = true))
        for (href in listOf("https://a:b@host/path", "file:///path", "https:///path", "https://host\\@other/"))
            assertNull(webAddress(href))
    }
    @Test fun matchesMessageBodyParticipantsAndLocalDateTogether() {
        val m = message(5, ""","peer_from":"Build","peer_to":"Review","peer_subject":"Result","body":"通过"""")
        for (term in listOf("build", "review", "result", "通过", "Agent"))
            assertTrue(m.matches(term, dayOf(5)))
        assertFalse(m.matches("通过", dayOf(86405)))
        assertFalse(m.matches("其他", null))
    }
    @Test fun recipientFallbackNeverGuessesBetweenNames() {
        val m = message(3, ""","peer_thread":"g","peer_to":"Review"""")
        val one = row("""{"id":"g","members":[{"ref":"a","channel":"Review"}]}""")
        val two = row("""{"id":"g","members":[{"ref":"a","channel":"Review"},{"ref":"b","channel":"Review"}]}""")
        val mail = Mail(groups = listOf(one), avatars = row("""{"a":"fox","b":"cat"}"""))
        assertEquals("fox", mail.recipientAvatar(m))
        assertEquals("", mail.copy(groups = listOf(two)).recipientAvatar(m))
        assertEquals("cat", mail.recipientAvatar(m.updated("peer_to_ref", JsonPrimitive("b"))))
    }
    @Test fun retriesKeepNonceAndGroupMentionsUseReferences() {
        val group = row("""{"id":"g","name":"Group"}""")
        val thread = Thread("peer/g", "Group", emptyList(), group)
        val draft = Draft().apply {
            text = " first "
            quote = message(2)
            mentions = mapOf("ref1" to "Review")
        }
        val sent = draft.payload(thread)
        assertEquals("first", sent.str("body"))
        assertEquals(2, sent.num("quote_id"))
        assertEquals("g", sent.str("group_id"))
        assertEquals(JsonArray(listOf(JsonPrimitive("ref1"))), sent["mentions"])
        assertFalse("session_message_id" in sent)
        assertEquals(sent, draft.payload(thread))
        draft.text = "second"
        assertNotEquals(sent.str("idempotency_key"), draft.payload(thread).str("idempotency_key"))
    }
    @Test fun invitesNeedAnHttpsServerAndCode() {
        val code = "a".repeat(32)
        assertEquals("https://example.org/a/", pairingInvite("""{"url":"https://example.org/a/","code":"$code"}""")?.url)
        for (bad in listOf(null, "", "https://example.org", "[]", """{"url":"http://example.org/","code":"$code"}""",
            """{"url":"https://example.org/","code":"123"}""", """{"url":"https://example.org/","code":7}"""))
            assertNull(pairingInvite(bad))
    }
    @Test fun archiveHasNoTokenOrPrivileges(){
        val a=Account("https://example.org/","a".repeat(16),"b".repeat(64),true,emptyList())
        val archive=Account.parse(a.archive())
        assertFalse(archive.paired)
        assertFalse(archive.admin)
        assertFalse(a.toString().contains(a.token))
        assertEquals(a,Account.parse(a.encode()))
    }
}
