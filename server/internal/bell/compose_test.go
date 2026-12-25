package bell

import (
	"encoding/json"
	"strconv"
	"strings"
	"testing"
)

func TestOwnerComposeAndQuote(t *testing.T) {
	f := setup(t)
	other, phone := f.ownerPhone(), f.phone()
	a := createTestKey(f, phone, "Build")
	b := createTestKey(f, phone, "Review")
	c := createTestKey(f, phone, "Publish")
	outsider := createTestKey(f, other, "Build")
	group := setTestGroup(f, phone, "", a.ID, b.ID, c.ID)
	send := func(device Session, input postInput, status int) Receipt {
		t.Helper()
		raw, _ := json.Marshal(input)
		result := f.call("POST", "/v1/compose", device.Token, string(raw), status)
		var receipt Receipt
		if status < 300 && (json.Unmarshal([]byte(result), &receipt) != nil || receipt.ID == 0) {
			t.Fatal(result)
		}
		return receipt
	}
	read := func(key testCredential) []peerLetter {
		return peerCall[peerPage](f, key.Key, "read_messages", peerRead{From: "user"}).Messages
	}
	first, err := f.b.inbox(phone.ID, 0)
	if err != nil || len(first) != 3 {
		t.Fatal(first, err)
	}
	direct := postInput{Source: first[0].ID, Body: "rebuild", Quote: first[0].ID, Nonce: "1"}
	send(other, direct, 404)
	private := send(phone, direct, 201)
	if r := send(phone, direct, 200); !r.Duplicate || r.ID != private.ID {
		t.Fatal(r)
	}
	direct.Body = "different"
	send(phone, direct, 409)
	if got := read(a); len(got) != 1 || got[0].From.ID != "user" || got[0].Channel != "Build" || got[0].Quote == nil || got[0].Quote.Text != "Ready" {
		t.Fatal(got)
	}
	if len(read(b)) != 0 || len(read(outsider)) != 0 {
		t.Fatal("private post leaked")
	}
	send(phone, postInput{Source: private.ID, Body: "more", Quote: private.ID, Nonce: "2"}, 201)
	send(phone, postInput{Source: first[1].ID, Body: "wrong", Quote: private.ID, Nonce: "3"}, 422)
	send(phone, postInput{Group: group, Body: "wrong", Quote: private.ID, Nonce: "4"}, 422)
	broad := postInput{Group: group, Body: "all", Nonce: "5"}
	send(other, broad, 404)
	all := send(phone, broad, 201)
	mention := postInput{Group: group, Body: "please review", Quote: all.ID, Nonce: "6", Mentions: []string{first[1].AvatarRef}}
	post := send(phone, mention, 201)
	invalid := mention
	invalid.Nonce = "7"
	invalid.Mentions = []string{first[1].AvatarRef, "bad"}
	send(phone, invalid, 409)
	invalid.Mentions = []string{first[1].AvatarRef, first[1].AvatarRef}
	send(phone, invalid, 409)
	checkGroup := func(k testCredential, prior int, mentioned bool) {
		t.Helper()
		got := read(k)
		if len(got) != prior+2 || got[prior].Mentioned || got[prior].Body != "all" {
			t.Fatal(got)
		}
		m := got[prior+1]
		if m.MessageID != post.ID || m.Body != mention.Body || m.From.Group != "Team" ||
			m.Mentioned != mentioned || len(m.Mentions) != 1 || m.Mentions[0] != "Review" ||
			m.Quote == nil || m.Quote.Author != "user" || m.Quote.Text != "all" {
			t.Fatal(m)
		}
	}
	checkGroup(b, 0, true)
	checkGroup(a, 2, false)
	if got := read(outsider); len(got) != 0 {
		t.Fatal("group post leaked")
	}
	check := func(expect bool) {
		rows, err := f.b.inbox(phone.ID, all.ID-1)
		if err != nil || len(rows) != 2 || rows[0].PeerReceived != expect || rows[1].PeerReceived != expect || !rows[1].FromUser || rows[1].PeerThread != group || rows[1].Quote == nil || len(rows[1].Mentions) != 1 || rows[1].Mentions[0] != "Review" || len(rows[1].MentionRefs) != 1 || rows[1].MentionRefs[0] != first[1].AvatarRef {
			t.Fatal(rows, err)
		}
		delta, err := f.b.peerReceipts(t.Context(), phone.ID, []int64{all.ID, post.ID})
		if err != nil || (expect && len(delta) != 2) || (!expect && len(delta) != 0) {
			t.Fatal(delta, err)
		}
	}
	check(false)
	checkGroup(c, 0, false)
	check(true)
	multi := postInput{Group: group, Body: "please check", Quote: post.ID, Nonce: "8", Mentions: []string{first[0].AvatarRef, first[2].AvatarRef}}
	send(phone, multi, 201)
	for _, k := range []testCredential{a, b, c} {
		page := read(k)
		last := page[len(page)-1]
		if last.Body != multi.Body || last.Mentioned != (k.ID != b.ID) || last.Quote == nil || last.Quote.Text != mention.Body {
			t.Fatal(last)
		}
	}
	// Reproduce the historical delivery snapshot for an older post that
	// only Review received. Neither a retry nor a quote may widen it.
	legacy := postInput{Group: group, Body: "old limited post", Nonce: "9", Mentions: []string{first[1].AvatarRef}}
	old := send(phone, legacy, 201)
	if _, err := f.b.db.Exec("DELETE FROM user_targets WHERE msg=? AND key_id!=?", old.ID, b.ID); err != nil {
		t.Fatal(err)
	}
	send(phone, legacy, 200)
	send(phone, postInput{Group: group, Body: "no leak", Quote: old.ID, Nonce: "10", Mentions: legacy.Mentions}, 422)
	for _, k := range []testCredential{a, b, c} {
		page := read(k)
		if (page[len(page)-1].MessageID == old.ID) != (k.ID == b.ID) {
			t.Fatal("old post visibility changed")
		}
	}
	if got, err := f.b.inbox(phone.ID, private.ID-1); err != nil || got[0].AvatarRef != first[0].AvatarRef || !got[0].FromUser || got[0].ID != private.ID {
		t.Fatal(got, err)
	}
	setTestGroup(f, phone, group, a.ID, c.ID)
	if len(read(b)) != 0 {
		t.Fatal("removed member retained access")
	}
}

func TestGroupPicture(t *testing.T) {
	f := setup(t)
	p := f.phone()
	a, b := createTestKey(f, p, "a"), createTestKey(f, p, "b")
	id := setTestGroup(f, p, "", a.ID, b.ID)
	groups, err := f.b.groups(t.Context(), f.b.keys[hash(a.Key)].user)
	if err != nil || len(groups) != 1 {
		t.Fatal(err)
	}
	ids := []string{}
	for _, m := range groups[0].Members {
		ids = append(ids, strconv.FormatInt(m.Message, 10))
	}
	payload := "{\"name\":\"Team\",\"message_ids\":[" + strings.Join(ids, ",") + "],"
	f.call("PUT", "/v1/peer-groups/"+id, p.Token, payload+"\"image_base64\":\"invalid\"}", 422)
	f.call("PUT", "/v1/peer-groups/"+id, p.Token, payload+"\"avatar\":\"rocket\"}", 200)
	changes, err := f.b.avatarChanges(p.ID, 0)
	if err != nil || len(changes) != 1 || changes[0].Ref != groups[0].AvatarRef || changes[0].Avatar != "rocket" {
		t.Fatal(changes, err)
	}
	f.call("DELETE", "/v1/peer-groups/"+id, p.Token, "", 204)
	if changes, err := f.b.avatarChanges(p.ID, 0); err != nil || len(changes) != 0 {
		t.Fatal(changes, err)
	}
}
