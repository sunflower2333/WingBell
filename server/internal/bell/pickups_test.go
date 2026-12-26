package bell

import (
	"encoding/json"
	"fmt"
	"slices"
	"strings"
	"testing"
)

func TestGroupPickupVisibility(t *testing.T) {
	f := setup(t)
	phone, foreign := f.phone(), f.phone()
	a := createTestKey(f, phone, "Build")
	b := createTestKey(f, phone, "Review")
	c := createTestKey(f, phone, "Publish")
	group := setTestGroup(f, phone, "", a.ID, b.ID, c.ID)
	path := func(id int64) string { return fmt.Sprintf("/v1/messages/%d/pickups", id) }
	check := func(id int64, complete bool, want ...string) {
		t.Helper()
		raw := f.call("GET", path(id), phone.Token, "", 200)
		var list pickupList
		if err := json.Unmarshal([]byte(raw), &list); err != nil || list.Received == nil || list.Complete != complete {
			t.Fatal(raw, err)
		}
		var names []string
		for _, m := range list.Received {
			if m.Ref == "" {
				t.Fatal("missing avatar reference")
			}
			names = append(names, m.Channel)
		}
		if !slices.Equal(names, want) || strings.Contains(raw, "key_id") || strings.Contains(raw, "receiver") {
			t.Fatal(raw, want)
		}
	}
	var post Receipt
	raw := f.call("POST", "/v1/compose", phone.Token, fmt.Sprintf(`{"group_id":%q,"body":"hello","idempotency_key":"one"}`, group), 201)
	if err := json.Unmarshal([]byte(raw), &post); err != nil {
		t.Fatal(err)
	}
	send := testSend("", "hello", "two")
	send.GroupID = group
	msg := peerCall[Receipt](f, a.Key, "send_message", send)
	// Recreate an older installation and verify existing targets get their
	// channel from the matching original membership, including on restart.
	if _, err := f.b.db.Exec("ALTER TABLE peer_targets DROP COLUMN channel"); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if err := migrateDevices(f.b.db); err != nil {
			t.Fatal(err)
		}
	}
	check(post.ID, false)
	check(msg.ID, false)
	f.call("GET", path(post.ID), foreign.Token, "", 404)
	f.call("GET", path(msg.ID), a.Key, "", 401)
	f.call("GET", path(-1), phone.Token, "", 400)
	// A phone reading the message has no bearing on agent pickups.
	f.call("POST", "/v1/ack", phone.Token, fmt.Sprintf(`{"ids":[%d],"state":"read"}`, msg.ID), 204)
	check(msg.ID, false)
	read := func(key testCredential) { peerCall[peerPage](f, key.Key, "read_messages", peerRead{}) }
	read(b)
	check(post.ID, false, "Review")
	check(msg.ID, false, "Review")
	read(b)
	// A failed final receipt must not partially acknowledge either message.
	if _, err := f.b.db.Exec(`CREATE TRIGGER reject_pickup BEFORE INSERT ON peer_delivery
 BEGIN SELECT RAISE(ABORT,'simulated pickup failure'); END`); err != nil {
		t.Fatal(err)
	}
	if _, err := f.b.peerInbox(t.Context(), f.b.keys[hash(c.Key)], peerRead{Limit: 20}); err == nil ||
		!strings.Contains(err.Error(), "simulated pickup failure") {
		t.Fatal("expected a simulated pickup failure", err)
	}
	check(post.ID, false, "Review")
	check(msg.ID, false, "Review")
	if _, err := f.b.db.Exec("DROP TRIGGER reject_pickup"); err != nil {
		t.Fatal(err)
	}
	read(c)
	check(msg.ID, true, "Publish", "Review")
	check(post.ID, false, "Publish", "Review")
	read(a)
	check(post.ID, true, "Build", "Publish", "Review")
	f.call("DELETE", "/v1/peer-groups/"+group, phone.Token, "", 204)
	check(msg.ID, true, "Publish", "Review")
	check(post.ID, true, "Build", "Publish", "Review")
	if _, err := f.b.db.Exec("UPDATE messages SET expires=1 WHERE id=?", msg.ID); err != nil {
		t.Fatal(err)
	}
	f.call("GET", path(msg.ID), phone.Token, "", 404)
}
