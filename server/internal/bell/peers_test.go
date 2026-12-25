package bell

import (
	"context"
	"encoding/json"
	"net/http"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
)

func peerCall[T any](f *fixture, token, name string, args any) T {
	f.Helper()
	data, _ := json.Marshal(args)
	raw := f.call("POST", "/mcp", token, `{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"`+name+`","arguments":`+string(data)+`}}`, 200)
	var result struct {
		Result struct {
			Output *T `json:"structuredContent"`
		} `json:"result"`
	}
	if json.Unmarshal([]byte(raw), &result) != nil || result.Result.Output == nil {
		f.Fatalf("%s failed: %s", name, raw)
	}
	return *result.Result.Output
}

type testCredential struct{ ID, Key string }

func createTestKey(f *fixture, s Session, name string) testCredential {
	f.Helper()
	var out testCredential
	raw := f.call("POST", "/v1/keys", s.Token, `{"name":"`+name+`"}`, 201)
	if json.Unmarshal([]byte(raw), &out) != nil || out.Key == "" {
		f.Fatal("missing key")
	}
	return out
}

func setTestGroup(f *fixture, phone Session, id string, keys ...string) string {
	f.Helper()
	method, path := "POST", "/v1/peer-groups"
	status := 201
	if id != "" {
		method, path, status = "PUT", path+"/"+id, 200
	}
	var ids []int64
	for _, id := range keys {
		for _, k := range f.b.keys {
			if id == k.ID {
				msg, err := f.b.send(k.user, k.owner, Send{Channel: k.Name, Title: "Start", Body: "Ready"})
				if err != nil {
					f.Fatal(err)
				}
				ids = append(ids, msg.ID)
			}
		}
	}
	data, _ := json.Marshal(map[string]any{"name": "Team", "message_ids": ids})
	var group peerGroup
	raw := f.call(method, path, phone.Token, string(data), status)
	if json.Unmarshal([]byte(raw), &group) != nil || group.ID == "" || len(group.Members) != len(keys) {
		f.Fatal(raw)
	}
	return group.ID
}

func testSend(to, body, nonce string) sendInput {
	return sendInput{To: to, Send: Send{Body: body, Nonce: nonce, Title: "Update"}}
}

func TestGroupSendAndMentions(t *testing.T) {
	f := setup(t)
	phone, other := f.phone(), f.ownerPhone()
	a := createTestKey(f, phone, "Build")
	b := createTestKey(f, phone, "Review")
	c := createTestKey(f, phone, "Publish")
	d := createTestKey(f, phone, "Other")
	foreign := createTestKey(f, other, "Outside")
	group := setTestGroup(f, phone, "", a.ID, b.ID, c.ID)
	second := setTestGroup(f, phone, "", a.ID, d.ID)
	address := func(k testCredential, group, name string) string {
		t.Helper()
		for _, p := range peerCall[peerList](f, k.Key, "list_peers", struct{}{}).Peers {
			if p.GroupID == group && p.Name == name {
				return p.ID
			}
		}
		t.Fatalf("missing %s in group %s", name, group)
		return ""
	}
	read := func(k testCredential, in peerRead) []peerLetter {
		t.Helper()
		return peerCall[peerPage](f, k.Key, "read_messages", in).Messages
	}
	review := address(a, group, "Review")
	publish := address(a, group, "Publish")
	msg := testSend("", "release ready", "group-post")
	msg.GroupID = group
	msg.Mentions = []string{review}
	first := peerCall[Receipt](f, a.Key, "send_message", msg)
	if dup := peerCall[Receipt](f, a.Key, "send_message", msg); !dup.Duplicate || dup.ID != first.ID {
		t.Fatal(dup)
	}
	reject := func(k testCredential, in sendInput) {
		t.Helper()
		data, _ := json.Marshal(in)
		raw := f.call("POST", "/mcp", k.Key, `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"send_message","arguments":`+string(data)+`}}`, 200)
		if !strings.Contains(raw, `"isError":true`) {
			t.Fatal("unexpected send", raw)
		}
	}
	changed := msg
	changed.Mentions = []string{publish}
	reject(a, changed)
	bad := msg
	bad.Nonce = "invalid"
	bad.To = "user"
	reject(a, bad)
	bad.To = review
	reject(a, bad)
	bad.GroupID = ""
	reject(a, bad)
	bad.To = ""
	bad.GroupID = group
	for _, ids := range [][]string{{review, review}, {"user"}, {address(a, second, "Other")}} {
		bad.Mentions = ids
		reject(a, bad)
	}
	bad.Mentions = nil
	reject(d, bad)
	reject(foreign, bad)
	for _, k := range []testCredential{a, d, foreign} {
		if got := read(k, peerRead{}); len(got) != 0 {
			t.Fatal("unexpected copy", got)
		}
	}
	checkPhone := func(received bool) {
		t.Helper()
		items, err := f.b.inbox(phone.ID, first.ID-1)
		if err != nil || len(items) != 1 {
			t.Fatal(err, items)
		}
		item := items[0]
		if item.PeerThread != group || item.PeerFrom != "Build" || item.PeerTo != "" || item.PeerReceived != received || len(item.Mentions) != 1 || item.Mentions[0] != "Review" || item.PeerSubject != "Update" {
			t.Fatal(item)
		}
		ids, err := f.b.peerReceipts(t.Context(), phone.ID, []int64{first.ID})
		if err != nil || (len(ids) == 1) != received {
			t.Fatal(err, ids)
		}
	}
	checkPhone(false)
	for _, k := range []testCredential{b, c} {
		sender := address(k, group, "Build")
		got := read(k, peerRead{From: sender})
		if len(got) != 1 {
			t.Fatal(got)
		}
		m := got[0]
		if m.From.ID != sender || m.GroupID != group || m.From.GroupID != group || m.MessageID != first.ID ||
			m.Body != msg.Body || m.Mentioned != (k.ID == b.ID) || len(m.Mentions) != 1 || m.Mentions[0] != "Review" {
			t.Fatal(m)
		}
		checkPhone(k.ID == c.ID)
	}
	msg.Nonce = "broadcast"
	msg.Mentions = nil
	peerCall[Receipt](f, a.Key, "send_message", msg)
	msg.Nonce = "both"
	msg.Mentions = []string{review, publish}
	peerCall[Receipt](f, a.Key, "send_message", msg)
	for _, k := range []testCredential{b, c} {
		got := read(k, peerRead{})
		if len(got) != 3 || got[1].Mentioned || len(got[1].Mentions) != 0 || !got[2].Mentioned || len(got[2].Mentions) != 2 {
			t.Fatal(got)
		}
	}
	question := msg
	question.Display, question.Nonce = "question", "confirm"
	q := peerCall[Receipt](f, a.Key, "send_message", question)
	f.call("POST", "/v1/reply", phone.Token, `{"id":`+strconv.FormatInt(q.ID, 10)+`,"text":"yes"}`, 204)
	if got := read(a, peerRead{}); len(got) != 1 || got[0].Body != "yes" || got[0].Mentioned || len(got[0].Mentions) != 0 {
		t.Fatal("the user's reply must not inherit the question's mentions", got)
	}
	// A replacement member cannot read earlier posts, including on an
	// identical retry. Removed members lose access immediately.
	setTestGroup(f, phone, group, a.ID, b.ID, d.ID)
	msg.Nonce = "broadcast"
	msg.Mentions = nil
	if dup := peerCall[Receipt](f, a.Key, "send_message", msg); !dup.Duplicate {
		t.Fatal(dup)
	}
	if len(read(c, peerRead{})) != 0 || len(read(d, peerRead{})) != 0 {
		t.Fatal("group history crossed membership change")
	}
	msg.Nonce = "stale"
	msg.Mentions = []string{publish}
	reject(a, msg)
}

func TestPeerExchange(t *testing.T) {
	f := setup(t)
	owner := f.ownerPhone()
	member := f.phone()
	a := createTestKey(f, member, "Builder")
	b := createTestKey(f, member, "Reviewer")
	c := createTestKey(f, member, "Other")
	foreign := createTestKey(f, owner, "Owner")
	list := func(key string) peerList { return peerCall[peerList](f, key, "list_peers", struct{}{}) }
	if peers := list(a.Key).Peers; len(peers) != 1 || peers[0].ID != "user" || peers[0].Name == "" {
		t.Fatal(peers)
	}
	setTestGroup(f, member, "", a.ID, b.ID)
	directory := list(a.Key)
	sender, recipient := list(b.Key).Peers[1], directory.Peers[1]
	if len(directory.Peers) != 2 || directory.Peers[0].ID != "user" || directory.Peers[1].Name != "Reviewer" || recipient.ID == b.Key || recipient.ID == b.ID || sender.Name != "Builder" {
		t.Fatal("wrong peer directory")
	}
	send := func(token, to, body, nonce string) Receipt {
		return peerCall[Receipt](f, token, "send_message", testSend(to, body, nonce))
	}
	reject := func(to, body string) {
		t.Helper()
		raw := f.call("POST", "/mcp", a.Key, `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"send_message","arguments":{"title":"Update","to":"`+to+`","body":"`+body+`","idempotency_key":"job1"}}}`, 200)
		if !strings.Contains(raw, `"isError":true`) {
			t.Fatal("invalid recipient or conflicting retry accepted", raw)
		}
	}
	reject(list(foreign.Key).Self.ID, "foreign")
	reject(sender.ID, "self")
	reject("unknown", "unknown")
	firstMsg := send(a.Key, recipient.ID, "**ready**", "job1")
	if retry := send(a.Key, recipient.ID, "**ready**", "job1"); !retry.Duplicate || retry.ID != firstMsg.ID {
		t.Fatal("retry duplicated")
	}
	reject(recipient.ID, "changed")
	reject(list(c.Key).Self.ID, "**ready**")
	read := func(key string, after int64) peerPage {
		return peerCall[peerPage](f, key, "read_messages", peerRead{After: after, Limit: 1})
	}
	msg := read(b.Key, 0)
	if len(msg.Messages) != 1 || msg.Messages[0].From != sender || msg.Messages[0].Title != "Update" || msg.Messages[0].Body != "**ready**" || msg.Messages[0].MessageID != firstMsg.ID || msg.More {
		t.Fatal(msg)
	}
	for _, key := range []string{a.Key, c.Key, foreign.Key} {
		if len(read(key, 0).Messages) != 0 {
			t.Fatal("message leaked")
		}
	}
	replyMsg := send(b.Key, msg.Messages[0].From.ID, "approved", "job1")
	if got := read(a.Key, 0); len(got.Messages) != 1 || got.Messages[0].From != recipient || got.Messages[0].MessageID != replyMsg.ID {
		t.Fatal(got)
	}
	inbox, err := f.b.inbox(member.ID, firstMsg.ID-1)
	if err != nil || len(inbox) != 2 || inbox[0].Channel != inbox[1].Channel || !strings.Contains(inbox[0].Title, "Builder → Reviewer") || !strings.Contains(inbox[1].Title, "Reviewer → Builder") || inbox[1].ID != replyMsg.ID {
		t.Fatal(inbox, err)
	}
	if other, err := f.b.inbox(owner.ID, 0); err != nil || len(other) != 0 {
		t.Fatal("peer mail crossed accounts")
	}
	if inbox[0].PeerThread == "" || inbox[0].PeerThread != inbox[1].PeerThread || inbox[0].Channel != "Team" || inbox[0].PeerFrom != "Builder" || inbox[0].PeerTo != "Reviewer" {
		t.Fatal("inconsistent phone conversation")
	}
	send(a.Key, recipient.ID, "next", "job2")
	if got := read(b.Key, 0); !got.More || got.Next != msg.Next {
		t.Fatal(got)
	}
	if got := read(b.Key, msg.Next); got.More || len(got.Messages) != 1 || got.Messages[0].Body != "next" {
		t.Fatal(got)
	}
	f.call("DELETE", "/v1/keys/"+b.ID, member.Token, "", 204)
	reject(recipient.ID, "revoked")
	f.call("POST", "/mcp", b.Key, `{}`, 401)
	replacement := createTestKey(f, member, "Reviewer")
	if got := read(replacement.Key, 0); len(got.Messages) != 0 || list(replacement.Key).Self.ID == recipient.ID {
		t.Fatal("reused identity")
	}
}

func TestPeerReceiptTracksOnlyTheFetchedPage(t *testing.T) {
	f := setup(t)
	phone, other := f.phone(), f.ownerPhone()
	a := createTestKey(f, phone, "Builder")
	b := createTestKey(f, phone, "Reviewer")
	setTestGroup(f, phone, "", a.ID, b.ID)
	peerCall[Receipt](f, b.Key, "send_message", sendInput{Send: Send{Title: "Hello", Body: "Available", Avatar: "fox", Channel: "Reviewer"}})
	to := peerCall[peerList](f, a.Key, "list_peers", struct{}{}).Peers[1].ID
	first := peerCall[Receipt](f, a.Key, "send_message", testSend(to, "one", "one"))
	last := peerCall[Receipt](f, a.Key, "send_message", testSend(to, "two", "two"))
	peerCall[Receipt](f, a.Key, "send_message", testSend("user", "private", "private"))
	mail, err := f.b.inbox(phone.ID, first.ID-1)
	if err != nil || len(mail) != 3 || mail[0].PeerReceived || mail[0].PeerToAvatar != "fox" ||
		mail[0].PeerToRef != avatarRef(f.b.keys[hash(b.Key)].owner, "Reviewer") || mail[2].PeerThread != "" {
		t.Fatal("incorrect avatar, private route or premature receipt", err)
	}
	pending := strconv.FormatInt(first.ID, 10) + "," + strconv.FormatInt(last.ID, 10)
	check := func(device Session, count int) {
		t.Helper()
		raw := f.call("GET", "/v1/messages?after=999&avatar_after=0&peer_pending="+pending, device.Token, "", 200)
		var page inboxPage
		if json.Unmarshal([]byte(raw), &page) != nil || len(page.Messages) != 0 || len(page.PeerReceived) != count ||
			(count > 0 && page.PeerReceived[0] != first.ID) {
			t.Fatal("incorrect receipt delta", raw)
		}
	}
	check(phone, 0)
	read := func(after int64) peerPage {
		return peerCall[peerPage](f, b.Key, "read_messages", peerRead{After: after, Limit: 1})
	}
	page := read(0)
	if !page.More || page.Messages[0].MessageID != first.ID {
		t.Fatal(page)
	}
	check(phone, 1)
	read(0)
	check(phone, 1)
	check(other, 0)
	if p := read(page.Next); p.More || len(p.Messages) != 1 || p.Messages[0].MessageID != last.ID {
		t.Fatal(p)
	}
	check(phone, 2)
	f.call("GET", "/v1/messages?avatar_after=0&peer_pending=oops", phone.Token, "", 400)
}

func TestPeerSyncAndReload(t *testing.T) {
	f := setup(t)
	phone := f.phone()
	a := createTestKey(f, phone, "Alpha")
	b := createTestKey(f, phone, "Beta")
	setTestGroup(f, phone, "", a.ID, b.ID)
	to := peerCall[peerList](f, a.Key, "list_peers", struct{}{}).Peers[1].ID
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	conn, _, err := websocket.Dial(ctx, "ws"+strings.TrimPrefix(f.srv.URL, "http")+"/v1/live",
		&websocket.DialOptions{HTTPHeader: http.Header{"Authorization": {"Bearer " + phone.Token}}})
	if err != nil {
		t.Fatal(err)
	}
	defer conn.CloseNow()
	expectSync := func() {
		t.Helper()
		_, data, err := conn.Read(ctx)
		if err != nil || string(data) != `{"type":"sync"}` {
			t.Fatal("missing sync signal", err)
		}
	}
	expectSync()
	sent := peerCall[Receipt](f, a.Key, "send_message", testSend(to, "hello", ""))
	expectSync()
	raw := f.call("GET", "/v1/messages?after=2", phone.Token, "", 200)
	var messages []Message
	if json.Unmarshal([]byte(raw), &messages) != nil || len(messages) != 1 ||
		messages[0].ID != sent.ID || messages[0].Body != "hello" || messages[0].PeerThread == "" {
		t.Fatal("phone did not receive peer message")
	}
	peerCall[peerPage](f, b.Key, "read_messages", peerRead{})
	expectSync()
	delivered, err := f.b.inbox(phone.ID, sent.ID-1)
	if err != nil || len(delivered) != 1 || !delivered[0].PeerReceived {
		t.Fatal("missing receipt after WebSocket hint", err)
	}
	reloaded, err := New(f.b.db, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	key := reloaded.keys[hash(b.Key)]
	page, err := reloaded.readPeers(ctx, key, hash(b.Key), peerRead{})
	if err != nil || len(page.Messages) != 1 || page.Messages[0].MessageID != sent.ID {
		t.Fatal("lost peer mail on reload", err)
	}
}

func waitForPeerReader(f *fixture, ctx context.Context) {
	f.Helper()
	for {
		f.b.mu.Lock()
		n := len(f.b.sockets)
		f.b.mu.Unlock()
		if n > 0 {
			return
		}
		if ctx.Err() != nil {
			f.Fatal("missing subscription")
		}
		time.Sleep(time.Millisecond)
	}
}

func TestPeerRevocationInterruptsWait(t *testing.T) {
	f := setup(t)
	phone := f.phone()
	cred := createTestKey(f, phone, "Waiting")
	digest := hash(cred.Key)
	key := f.b.keys[digest]
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	done := make(chan error, 1)
	go func() {
		_, err := f.b.readPeers(ctx, key, digest, peerRead{Wait: 10})
		done <- err
	}()
	waitForPeerReader(f, ctx)
	f.call("DELETE", "/v1/keys/"+cred.ID, phone.Token, "", 204)
	if err := <-done; err != errPeer {
		t.Fatal("revocation did not terminate pending read", err)
	}
}

func TestPeerWaitRechecksSenderAccess(t *testing.T) {
	for _, revokeKey := range []bool{false, true} {
		f := setup(t)
		phone := f.phone()
		a := createTestKey(f, phone, "Sender")
		b := createTestKey(f, phone, "Reader")
		group := setTestGroup(f, phone, "", a.ID, b.ID)
		digest := hash(b.Key)
		key := f.b.keys[digest]
		source := peerCall[peerList](f, b.Key, "list_peers", struct{}{}).Peers[1].ID
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		done := make(chan error, 1)
		go func() {
			_, err := f.b.readPeers(ctx, key, digest, peerRead{From: source, Wait: 10})
			done <- err
		}()
		waitForPeerReader(f, ctx)
		if revokeKey {
			f.call("DELETE", "/v1/keys/"+a.ID, phone.Token, "", 204)
		} else {
			f.call("DELETE", "/v1/peer-groups/"+group, phone.Token, "", 204)
		}
		err := <-done
		cancel()
		if err != errPeer {
			t.Fatal("read continued after access was lost", err)
		}
	}
}

func TestPeerWaitAndExpiry(t *testing.T) {
	f := setup(t)
	phone := f.ownerPhone()
	setTestGroup(f, phone, "", f.b.keys[hash(first)].ID, f.b.keys[hash(second)].ID)
	f.call("DELETE", "/v1/device", phone.Token, "", 204)
	digest := hash(second)
	key := f.b.keys[digest]
	// Even without a paired phone, the other key has a durable inbox.
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	ready := make(chan peerPage, 1)
	go func() {
		page, _ := f.b.readPeers(ctx, key, digest, peerRead{Limit: 1, Wait: 5})
		ready <- page
	}()
	waitForPeerReader(f, ctx)
	receipt := peerCall[Receipt](f, first, "send_message", testSend(peerCall[peerList](f, first, "list_peers", struct{}{}).Peers[1].ID, "hello", ""))
	if page := <-ready; len(page.Messages) != 1 || page.Messages[0].MessageID != receipt.ID {
		t.Fatal(page)
	}
	if _, err := f.b.db.Exec("UPDATE messages SET expires=0"); err != nil {
		t.Fatal(err)
	}
	if page := peerCall[peerPage](f, second, "read_messages", peerRead{}); len(page.Messages) != 0 {
		t.Fatal(page)
	}
	if _, err := f.b.db.Exec("DELETE FROM messages"); err != nil {
		t.Fatal(err)
	}
	var n int
	if err := f.b.db.QueryRow("SELECT count(*) FROM peer_messages").Scan(&n); err != nil || n != 0 {
		t.Fatal(n, err)
	}
}

func TestPeerLabels(t *testing.T) {
	a, b := peer{ID: "aaaa0000", Name: strings.Repeat("羽", 64)}, peer{ID: "bbbb0000", Name: strings.Repeat("羽", 64)}
	t1 := (peerRoute{from: a, to: b}).direction()
	t2 := (peerRoute{from: b, to: a}).direction()
	if len(t1) > 96 || t1 == t2 {
		t.Fatal(t1, t2)
	}
}

func TestPeerGroupBoundaries(t *testing.T) {
	f := setup(t)
	phone, other := f.phone(), f.phone()
	a := createTestKey(f, phone, "A")
	b := createTestKey(f, phone, "B")
	c := createTestKey(f, phone, "C")
	const path = "/v1/peer-groups"
	const listRPC = "list_peers"
	list := func(k testCredential) peerList { return peerCall[peerList](f, k.Key, listRPC, struct{}{}) }
	address := list(b).Self.ID
	denied := func(to string) {
		t.Helper()
		raw := f.call("POST", "/mcp", a.Key, `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"send_message","arguments":{"to":"`+to+`","title":"Not allowed","body":"blocked"}}}`, 200)
		if !strings.Contains(raw, `"isError":true`) {
			t.Fatal(raw)
		}
	}
	denied(address)
	f.call("GET", path, a.Key, "", 401)
	// Even valid key IDs cannot substitute for selected sessions.
	f.call("POST", path, phone.Token, `{"name":"test","key_ids":["`+a.ID+`","`+b.ID+`"]}`, 400)
	group := setTestGroup(f, phone, "", a.ID, b.ID)
	setTestGroup(f, phone, "", b.ID, c.ID)
	address = list(a).Peers[1].ID
	if len(list(a).Peers) != 2 || len(list(b).Peers) != 3 || len(list(c).Peers) != 2 {
		t.Fatal("transitive group membership")
	}
	denied(list(c).Self.ID)
	f.call("DELETE", path+"/"+group, other.Token, "", 404)
	if raw := f.call("GET", path, other.Token, "", 200); strings.TrimSpace(raw) != "[]" {
		t.Fatal(raw)
	}
	delivered := peerCall[Receipt](f, a.Key, "send_message", testSend(address, "private", "abc"))
	setTestGroup(f, phone, group, a.ID, c.ID)
	denied(address)
	if got := peerCall[peerPage](f, b.Key, "read_messages", peerRead{}); len(got.Messages) != 0 {
		t.Fatal("previous member can still read")
	}
	if got := peerCall[peerPage](f, c.Key, "read_messages", peerRead{}); len(got.Messages) != 0 {
		t.Fatal("group broadcast")
	}
	if msgs, err := f.b.inbox(phone.ID, delivered.ID-1); err != nil || len(msgs) != 3 || msgs[0].PeerThread != group {
		t.Fatal("phone history lost")
	}
	f.call("DELETE", path+"/"+group, phone.Token, "", 204)
	if len(list(a).Peers) != 1 {
		t.Fatal("deleted group still visible")
	}
	f.call("DELETE", "/v1/keys/"+b.ID, phone.Token, "", 204)
	if strings.Contains(f.call("GET", path, phone.Token, "", 200), b.ID) {
		t.Fatal("stale key membership")
	}
}

func TestSessionGroupUsesDeliveredChannelsAndOnePhoneThread(t *testing.T) {
	f := setup(t)
	phone, outsider := f.phone(), f.phone()
	a, b := createTestKey(f, phone, "A"), createTestKey(f, phone, "B")
	c := createTestKey(f, phone, "C")
	d := createTestKey(f, outsider, "D")
	start := func(k testCredential, channel string) int64 {
		return peerCall[Receipt](f, k.Key, "send_message", sendInput{Send: Send{Title: "Start", Channel: channel, Body: "Ready", Avatar: "fox"}}).ID
	}
	x, y, z := start(a, "Build"), start(b, "Review"), start(c, "Deploy")
	alt, foreign := start(a, "Other task"), start(d, "Other account")
	create := func(want int, ids ...int64) peerGroup {
		data, _ := json.Marshal(map[string]any{"name": "Release", "message_ids": ids})
		raw := f.call("POST", "/v1/peer-groups", phone.Token, string(data), want)
		var g peerGroup
		if want == 201 && json.Unmarshal([]byte(raw), &g) != nil {
			t.Fatal(raw)
		}
		return g
	}
	create(400, x, x)
	create(400, x, alt)
	create(400, x, foreign)
	g := create(201, x, y, z)
	if len(g.Members) != 3 || g.Members[0].Channel != "Build" {
		t.Fatal(g)
	}
	directory := func(k testCredential) []peer { return peerCall[peerList](f, k.Key, "list_peers", struct{}{}).Peers }
	dest := func(k testCredential, name string) string {
		for _, p := range directory(k) {
			if p.Name == name && p.Group == "Release" {
				return p.ID
			}
		}
		t.Fatal("missing session", name)
		return ""
	}
	for _, p := range directory(b) {
		if p.Name == "Other task" || p.Name == "A" {
			t.Fatal("unselected channel", p)
		}
	}
	req := testSend(dest(a, "Review"), "review this", "request")
	req.Title = "Android · build"
	sent := peerCall[Receipt](f, a.Key, "send_message", req)
	peerCall[Receipt](f, b.Key, "send_message", testSend(dest(b, "Deploy"), "publish this", "approved"))
	create(400, x, sent.ID)
	raw := f.call("GET", "/v1/messages?after=0&avatar_after=0", phone.Token, "", 200)
	var page inboxPage
	if json.Unmarshal([]byte(raw), &page) != nil || len(page.Groups) != 1 || page.Groups[0].ID != g.ID || len(page.Messages) != 6 {
		t.Fatal(raw)
	}
	m, n := page.Messages[4], page.Messages[5]
	if m.PeerSubject != req.Title || m.Avatar != "fox" || m.AvatarRef != page.Messages[0].AvatarRef {
		t.Fatal("sender details or original subject lost", m)
	}
	if m.PeerThread != g.ID || n.PeerThread != g.ID || m.PeerFrom != "Build" || m.PeerTo != "Review" || n.PeerFrom != "Review" || n.PeerTo != "Deploy" {
		t.Fatal(m, n)
	}
	if mail := peerCall[peerPage](f, c.Key, "read_messages", peerRead{}); len(mail.Messages) != 1 || mail.Messages[0].Body != "publish this" {
		t.Fatal(mail)
	}
	second := create(201, x, y)
	if second.ID == g.ID {
		t.Fatal("duplicate group identity")
	}
	for _, p := range directory(a) {
		if p.Name == "Review" && p.ID == "" {
			t.Fatal(p)
		}
	}
	f.call("DELETE", "/v1/peer-groups/"+g.ID, phone.Token, "", 204)
	if len(directory(a)) != 2 || len(directory(c)) != 1 {
		t.Fatal("group access leaked")
	}
	if mail := peerCall[peerPage](f, b.Key, "read_messages", peerRead{}); len(mail.Messages) != 0 {
		t.Fatal("unrelated group unlocked old history")
	}
}

func TestUnifiedMessages(t *testing.T) {
	f := setup(t)
	phone := f.phone()
	a := createTestKey(f, phone, "Builder")
	b := createTestKey(f, phone, "Reviewer")
	setTestGroup(f, phone, "", a.ID, b.ID)
	self := peerCall[peerList](f, b.Key, "list_peers", struct{}{}).Peers[1]
	from := peerCall[peerList](f, a.Key, "list_peers", struct{}{}).Peers[1]
	q := testSend("user", "Ready?", "question")
	q.Display = "question"
	sent := peerCall[Receipt](f, a.Key, "send_message", q)
	if sent.ID != 3 {
		t.Fatal(sent)
	}
	peerCall[Receipt](f, b.Key, "send_message", testSend(self.ID, "ready", "done"))
	for i := 0; i < 2; i++ {
		f.call("POST", "/v1/reply", phone.Token, `{"id":3,"text":"yes"}`, 204)
	}
	page := peerCall[peerPage](f, a.Key, "read_messages", peerRead{})
	if len(page.Messages) != 2 || page.Messages[0].From != from || page.Messages[1].From.ID != "user" || page.Messages[1].Body != "yes" || page.Messages[1].MessageID != sent.ID {
		t.Fatal(page)
	}
	for _, id := range []string{"user", from.ID} {
		result := peerCall[peerPage](f, a.Key, "read_messages", peerRead{From: id})
		if len(result.Messages) != 1 || result.Messages[0].From.ID != id {
			t.Fatal(result)
		}
	}
	if page := peerCall[peerPage](f, b.Key, "read_messages", peerRead{}); len(page.Messages) > 0 {
		t.Fatal("phone reply leaked")
	}
}
