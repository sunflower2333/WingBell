package bell

import (
	"fmt"
	"strings"
	"testing"
)

func TestConcurrentStorageRollover(t *testing.T) {
	f := setup(t)
	phone := f.phone()
	if err := f.b.ConfigureStorage("30", "drop_oldest"); err != nil {
		t.Fatal(err)
	}
	f.b.storage.messages = 32
	const writers = 8
	result := make(chan error, writers)
	for i := range writers {
		go func() {
			for n := range 40 {
				_, err := f.b.send(phone.UserID, fmt.Sprint(i), Send{
					Nonce: fmt.Sprint(n), Title: "burst", Body: "data",
				})
				if err != nil {
					result <- err
					return
				}
			}
			result <- nil
		}()
	}
	for range writers {
		if err := <-result; err != nil {
			t.Fatal(err)
		}
	}
	page, err := f.b.inbox(phone.ID, 0)
	if err != nil || len(page) != 32 {
		t.Fatal(len(page), err)
	}
	for i, m := range page {
		if m.ID != int64(320-31+i) {
			t.Fatalf("gap at %d: %d", i, m.ID)
		}
	}
	if n := count(t, f.b.db, "SELECT count(*) FROM deliveries"); n != 32 {
		t.Fatalf("unexpected delivery count: %d", n)
	}
	if n := count(t, f.b.db, "SELECT count(*) FROM pragma_foreign_key_check"); n != 0 {
		t.Fatal("orphaned rows")
	}
}

func TestComposeCanRolloverItsOwnSource(t *testing.T) {
	f := setup(t)
	phone := f.phone()
	key := createTestKey(f, phone, "Build")
	f.b.storage.dropOldest = true
	f.b.storage.messages = 1
	f.call("POST", "/v1/messages", key.Key, `{"title":"t","body":"start"}`, 202)
	first, err := f.b.inbox(phone.ID, 0)
	if err != nil || len(first) != 1 {
		t.Fatal(first, err)
	}
	input := fmt.Sprintf(`{"session_message_id":%d,"body":"ok","idempotency_key":"1"}`, first[0].ID)
	f.call("POST", "/v1/compose", phone.Token, input, 201)
	f.call("POST", "/v1/compose", phone.Token, input, 200)
	post, err := f.b.inbox(phone.ID, 0)
	if err != nil || len(post) != 1 || !post[0].FromUser || post[0].Body != "ok" {
		t.Fatal(post, err)
	}
}

func TestStorageConfiguration(t *testing.T) {
	f := setup(t)
	for _, settings := range [][2]string{{"0", ""}, {"31", ""}, {"7.5", ""}, {"", "drop"}} {
		if f.b.ConfigureStorage(settings[0], settings[1]) == nil || f.b.storage != defaultStorage() {
			t.Fatal("invalid configuration accepted", settings)
		}
	}
	phone := f.phone()
	key := createTestKey(f, phone, "Build")
	send := func(extra string) {
		f.call("POST", "/v1/messages", key.Key, `{"title":"Hello","body":"Hello"`+extra+`}`, 202)
	}
	send(`,"idempotency_key":"old"`)
	if err := f.b.ConfigureStorage("2", "reject"); err != nil {
		t.Fatal(err)
	}
	send(`,"idempotency_key":"normal"`)
	send(`,"idempotency_key":"short","ttl_seconds":45`)
	send(`,"idempotency_key":"progress","display":"live","task_id":"task"`)
	send(`,"idempotency_key":"end","display":"done","task_id":"task"`)
	src := count(t, f.b.db, "SELECT id FROM messages WHERE nonce='old'")
	f.call("POST", "/v1/compose", phone.Token, fmt.Sprintf(`{"session_message_id":%d,"body":"OK","idempotency_key":"post"}`, src), 201)
	for nonce, ttl := range map[string]int{"old": 604800, "normal": 172800, "short": 45, "progress": 900, "end": 172800, "post": 172800} {
		if got := count(t, f.b.db, "SELECT expires-created FROM messages WHERE nonce=?", nonce); got != ttl {
			t.Fatalf("%s got %d want %d", nonce, got, ttl)
		}
	}
}

func TestStorageEviction(t *testing.T) {
	f := setup(t)
	phone, other := f.phone(), f.phone()
	key := createTestKey(f, phone, "Build")
	send := func(k testCredential, nonce, body string, status int) {
		f.call("POST", "/v1/messages", k.Key, fmt.Sprintf(`{"title":"t","body":%q,"idempotency_key":%q}`, body, nonce), status)
	}
	send(createTestKey(f, other, "Build"), "isolated", "a", 202)
	f.b.storage.messages = 2
	send(key, "first", "a", 202)
	send(key, "expired", "b", 202)
	send(key, "third", "c", 429)
	if _, err := f.b.db.Exec("UPDATE messages SET expires=1 WHERE nonce='expired'"); err != nil {
		t.Fatal(err)
	}
	send(key, "third", "c", 202)
	f.b.storage.dropOldest = true
	send(key, "fourth", "d", 202)
	send(key, "fourth", "d", 202)
	check := func(want string) {
		t.Helper()
		var got string
		if err := f.b.db.QueryRow("SELECT group_concat(nonce) FROM (SELECT nonce FROM messages ORDER BY id)").Scan(&got); err != nil || got != want {
			t.Fatal(got, want, err)
		}
		if count(t, f.b.db, "SELECT count(*) FROM pragma_foreign_key_check") != 0 {
			t.Fatal("orphaned rows")
		}
	}
	check("isolated,third,fourth")
	f.b.storage.bytes = 512
	send(key, "oversize", strings.Repeat("a", 600), 429)
	check("isolated,third,fourth")
	// A later failure must undo the earlier eviction.
	if _, err := f.b.db.Exec(`CREATE TRIGGER fail_eviction AFTER DELETE ON messages BEGIN SELECT RAISE(ABORT,'injected failure'); END`); err != nil {
		t.Fatal(err)
	}
	if _, err := f.b.enqueue(phone.UserID, "test", Send{Title: "t", Body: "b", Nonce: "rollback"}, nil); err == nil || !strings.Contains(err.Error(), "injected failure") {
		t.Fatal("expected rollback")
	}
	check("isolated,third,fourth")
	if _, err := f.b.db.Exec("DROP TRIGGER fail_eviction"); err != nil {
		t.Fatal(err)
	}
	f.b.storage.messages = maxMessages
	size := count(t, f.b.db, "SELECT size FROM messages WHERE nonce='fourth'")
	f.b.storage.bytes = int64(size*2 - 1)
	send(key, "latest", "x", 202)
	check("isolated,latest")
}
