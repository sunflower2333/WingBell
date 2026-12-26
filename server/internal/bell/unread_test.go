package bell

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"
)

func (f *fixture) post(phone Session, input postInput) {
	f.Helper()
	raw, _ := json.Marshal(input)
	f.call("POST", "/v1/compose", phone.Token, string(raw), 201)
}

func TestOwnerPostsAreAnnounced(t *testing.T) {
	f := setup(t)
	phone := f.phone()
	key, other := createTestKey(f, phone, "Agent"), createTestKey(f, phone, "Other")
	n := 0
	send := func(k testCredential, channel string) Receipt {
		n++
		return peerCall[Receipt](f, k.Key, "send_message", sendInput{Send: Send{Title: "t", Body: "b", Channel: channel, Nonce: fmt.Sprint(n)}})
	}
	first := send(key, "")
	if first.Notice != "" || first.Unread != nil {
		t.Fatal("notice without unread posts", first)
	}
	f.post(phone, postInput{Source: first.ID, Body: "stop", Nonce: "1"})
	f.post(phone, postInput{Source: first.ID, Body: "use plan B", Nonce: "2"})
	if r := send(other, ""); r.Notice != "" {
		t.Fatal("another key was notified", r)
	}
	// Both results carry the notice until the posts are read.
	status := peerCall[DeliveryStatus](f, key.Key, "get_delivery_status", target{first.ID})
	r := send(key, "general")
	if len(r.Unread) != 1 || r.Unread[0].Count != 2 || r.Unread[0].Channel != "general" || status.Notice != r.Notice {
		t.Fatal(r, status)
	}
	// The arguments in the notice must work exactly as written.
	start := strings.Index(r.Notice, "{")
	end := strings.Index(r.Notice, "}")
	if start < 0 || end < start {
		t.Fatal(r.Notice)
	}
	var args peerRead
	if err := json.Unmarshal([]byte(r.Notice[start:end+1]), &args); err != nil {
		t.Fatal(err)
	}
	page := peerCall[peerPage](f, key.Key, "read_messages", args)
	if len(page.Messages) != 2 || page.Messages[0].Body != "stop" || page.Messages[0].Seen || page.Messages[1].Seen {
		t.Fatal(page)
	}
	if r := send(key, ""); r.Notice != "" || r.Unread != nil {
		t.Fatal("notice after reading", r)
	}
	for _, m := range peerCall[peerPage](f, key.Key, "read_messages", args).Messages {
		if !m.Seen {
			t.Fatal("repeated post is not marked", m)
		}
	}
	// The HTTP API carries the same fields.
	f.post(phone, postInput{Source: first.ID, Body: "again", Nonce: "3"})
	for _, raw := range []string{
		f.call("POST", "/v1/messages", key.Key, `{"title":"t","body":"b"}`, 202),
		f.call("GET", fmt.Sprint("/v1/messages/", first.ID), key.Key, "", 200),
	} {
		if !strings.Contains(raw, `"notice":`) || !strings.Contains(raw, `"count":1`) {
			t.Fatal(raw)
		}
	}
}

// Sessions that share a key must not consume each other's messages.
func TestUnreadPostsStayWithTheirChannel(t *testing.T) {
	f := setup(t)
	phone := f.phone()
	key := createTestKey(f, phone, "Agent")
	n := 0
	send := func(channel, display string) Receipt {
		n++
		return peerCall[Receipt](f, key.Key, "send_message", sendInput{Send: Send{Title: "t", Body: "b", Channel: channel, Display: display, Nonce: fmt.Sprint(n)}})
	}
	read := func(channel string) []peerLetter {
		return peerCall[peerPage](f, key.Key, "read_messages", peerRead{From: "user", Channel: channel}).Messages
	}
	build, docs := send("Build", ""), send("Docs", "")
	f.post(phone, postInput{Source: build.ID, Body: "for build", Nonce: "1"})
	f.post(phone, postInput{Source: docs.ID, Body: "for docs", Nonce: "2"})
	r := send("Build", "")
	if len(r.Unread) != 2 || r.Unread[0].Channel != "Build" || !strings.Contains(r.Notice, `"channel":"Build"`) || !strings.Contains(r.Notice, `also wrote to "Docs"`) {
		t.Fatal(r)
	}
	if got := read("Build"); len(got) != 1 || got[0].Body != "for build" {
		t.Fatal(got)
	}
	if r := send("Docs", ""); len(r.Unread) != 1 || r.Unread[0].Channel != "Docs" || strings.Contains(r.Notice, "Build") {
		t.Fatal("reading one channel cleared or kept the wrong post", r)
	}
	if got := read("Docs"); len(got) != 1 || got[0].Body != "for docs" {
		t.Fatal(got)
	}
	question := send("Docs", "question")
	f.call("POST", "/v1/reply", phone.Token, fmt.Sprintf(`{"id":%d,"text":"yes"}`, question.ID), 204)
	if len(read("Build")) != 1 || len(read("Docs")) != 2 || len(read("")) != 3 {
		t.Fatal("replies ignore the channel filter")
	}
}

// A post the agent can no longer read must not be announced forever.
func TestUnreadablePostsAreNotAnnounced(t *testing.T) {
	f := setup(t)
	phone := f.phone()
	a, b, c := createTestKey(f, phone, "Build"), createTestKey(f, phone, "Review"), createTestKey(f, phone, "Publish")
	group := setTestGroup(f, phone, "", a.ID, b.ID, c.ID)
	f.post(phone, postInput{Group: group, Body: "all", Nonce: "1"})
	announced := func(k testCredential) bool {
		r := peerCall[Receipt](f, k.Key, "send_message", sendInput{Send: Send{Title: "t", Body: "b", Channel: "Review"}})
		return r.Notice != ""
	}
	if !announced(b) {
		t.Fatal("group post was not announced")
	}
	setTestGroup(f, phone, group, a.ID, c.ID)
	if announced(b) {
		t.Fatal("removed member is still notified")
	}
	r := peerCall[Receipt](f, a.Key, "send_message", sendInput{GroupID: group, Send: Send{Title: "t", Body: "b"}})
	if len(r.Unread) != 1 || r.Unread[0].Channel != "Build" || !strings.Contains(r.Notice, `"channel":"Build"`) {
		t.Fatal("group sends must report the member's own channel", r)
	}
	if _, err := f.b.db.Exec("UPDATE messages SET expires=1 WHERE id IN (SELECT msg FROM user_posts)"); err != nil {
		t.Fatal(err)
	}
	if r := peerCall[Receipt](f, a.Key, "send_message", sendInput{GroupID: group, Send: Send{Title: "t", Body: "b"}}); r.Notice != "" {
		t.Fatal("expired post is still announced")
	}
}

func TestInstructionsReachClients(t *testing.T) {
	f := setup(t)
	key := createTestKey(f, f.phone(), "Agent")
	raw := f.call("POST", "/mcp", key.Key, `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}`, 200)
	var v struct {
		Result struct{ Instructions string } `json:"result"`
	}
	// Claude Code cuts server instructions at 2 KB.
	if json.Unmarshal([]byte(raw), &v) != nil || v.Result.Instructions != mcpInstructions || len(mcpInstructions) > 2000 {
		t.Fatal(raw)
	}
}
