package bell

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
	"golang.org/x/time/rate"
)

func count(t *testing.T, db *sql.DB, query string, args ...any) int {
	t.Helper()
	var n int
	if err := db.QueryRow(query, args...).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

// Cancelling a running query makes the pool open a new connection.
func interrupt(t *testing.T, db *sql.DB) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer cancel()
	var n int
	if db.QueryRowContext(ctx, "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c WHERE x<500000000) SELECT count(*) FROM c").Scan(&n) == nil {
		t.Fatal("query was not interrupted")
	}
}

func TestDeletedUserLosesAccessAfterInterruptedQuery(t *testing.T) {
	f := setup(t)
	s := f.phone()
	key := createTestKey(f, s, "Build")
	peerCall[Receipt](f, key.Key, "send_message", sendInput{Send: Send{Title: "t", Body: "secret"}})
	interrupt(t, f.b.db)
	if count(t, f.b.db, "PRAGMA foreign_keys") != 1 || count(t, f.b.db, "PRAGMA busy_timeout") != 5000 {
		t.Fatal("replacement connection lost its settings")
	}
	r := httptest.NewRequest("DELETE", "/", nil)
	r.SetPathValue("user", s.UserID)
	w := httptest.NewRecorder()
	f.b.deleteUser(w, r)
	if w.Code != 204 {
		t.Fatal(w.Code)
	}
	f.call("GET", "/v1/me/devices", s.Token, "", 401)
	f.call("POST", "/v1/messages", key.Key, `{"title":"t","body":"b"}`, 401)
	for _, table := range []string{"devices", "api_keys", "messages"} {
		if n := count(t, f.b.db, "SELECT count(*) FROM "+table+" WHERE user_id=?", s.UserID); n != 0 {
			t.Fatal(table, n)
		}
	}
}

// A 0.1.5 database whose user was deleted while foreign keys were off.
func TestUpgradeRemovesOrphanedAccess(t *testing.T) {
	file := filepath.Join(t.TempDir(), "bell.db")
	db, err := Open(file)
	if err != nil {
		t.Fatal(err)
	}
	for _, q := range []string{
		"INSERT INTO users VALUES('gone','Gone',1),('kept','Kept',1)",
		"INSERT INTO devices(id,hash,user_id) VALUES('d1','h1','gone'),('d2','h2','kept')",
		"INSERT INTO api_keys(id,name,digest,created,user_id) VALUES('k1','a','x1',1,'gone'),('k2','b','x2',1,'kept')",
		"INSERT INTO grants(hash,expires,user_id) VALUES('g1',9999999999,'gone')",
		"INSERT INTO grant_info VALUES('g1','i1','Gone','')",
	} {
		if _, err = db.Exec(q); err != nil {
			t.Fatal(err)
		}
	}
	for i, m := range [][2]any{{"key:k1", nil}, {"key:k2", nil}, {"\x00user:gone", nil}, {"\x00user:kept", "kept"}, {"legacy", nil}, {"key:revoked", "d2"}, {"key:lost", nil}} {
		id := i + 1
		if _, err = db.Exec("INSERT INTO messages(id,agent,nonce,spec,created,expires) VALUES(?,?,'n','{}',1,9999999999)", id, m[0]); err != nil {
			t.Fatal(err)
		}
		if m[1] == "kept" {
			_, err = db.Exec("INSERT INTO user_posts VALUES(?,'kept','','')", id)
		} else if m[1] != nil {
			_, err = db.Exec("INSERT INTO deliveries(msg,device,state,due) VALUES(?,?,'received',1)", id, m[1])
		}
		if err != nil {
			t.Fatal(err)
		}
	}
	for _, q := range []string{
		"PRAGMA foreign_keys=OFF", "DELETE FROM users WHERE id='gone'", "DROP INDEX messages_user", "DROP INDEX messages_arrival",
		"ALTER TABLE messages DROP COLUMN user_id", "ALTER TABLE messages DROP COLUMN size", "ALTER TABLE api_keys DROP COLUMN device",
	} {
		if _, err = db.Exec(q); err != nil {
			t.Fatal(q, err)
		}
	}
	db.Close()
	for range 2 { // The second start must not change anything.
		if db, err = Open(file); err != nil {
			t.Fatal(err)
		}
		b, err := New(db, nil, nil)
		if err != nil {
			t.Fatal(err)
		}
		if b.keys["x1"] != nil || b.keys["x2"] == nil {
			t.Fatal("wrong keys active after upgrade")
		}
		if count(t, db, "SELECT count(*) FROM devices WHERE id='d1'")+count(t, db, "SELECT count(*) FROM grants")+count(t, db, "SELECT count(*) FROM grant_info") != 0 {
			t.Fatal("orphaned access survived")
		}
		var owners string
		if err = db.QueryRow("SELECT group_concat(id||user_id||size,' ') FROM (SELECT * FROM messages ORDER BY id)").Scan(&owners); err != nil {
			t.Fatal(err)
		}
		if owners != "2kept2 4kept2 5owner2 6kept2" {
			t.Fatal(owners)
		}
		db.Close()
	}
}

func TestQuoteKeepsDirectMessagePrivate(t *testing.T) {
	f := setup(t)
	phone := f.phone()
	a, b, c := createTestKey(f, phone, "Build"), createTestKey(f, phone, "Review"), createTestKey(f, phone, "Publish")
	group := setTestGroup(f, phone, "", a.ID, b.ID, c.ID)
	var to string
	for _, p := range peerCall[peerList](f, a.Key, "list_peers", struct{}{}).Peers {
		if p.Name == "Review" {
			to = p.ID
		}
	}
	direct := peerCall[Receipt](f, a.Key, "send_message", testSend(to, "PRIVATE", "1"))
	shared := peerCall[Receipt](f, a.Key, "send_message", sendInput{GroupID: group, Send: Send{Title: "t", Body: "to all", Nonce: "2"}})
	quote := func(id int64, status int) {
		raw, _ := json.Marshal(postInput{Group: group, Body: "see this", Quote: id, Nonce: fmt.Sprint("q", id)})
		f.call("POST", "/v1/compose", phone.Token, string(raw), status)
	}
	quote(direct.ID, 422)
	quote(shared.ID, 201)
	// Both parties of the direct message may see it quoted.
	setTestGroup(f, phone, group, a.ID, b.ID)
	quote(direct.ID, 201)
}

func TestReplacedQuestionCannotBeAnswered(t *testing.T) {
	f := setup(t)
	phone := f.phone()
	key := createTestKey(f, phone, "Build")
	ask := func(nonce string) int64 {
		return peerCall[Receipt](f, key.Key, "send_message", sendInput{Send: Send{Title: "Deploy " + nonce, Body: "b", Display: "question", Task: "deploy", Channel: "c", Nonce: nonce}}).ID
	}
	answer := func(id int64, status int) {
		f.call("POST", "/v1/reply", phone.Token, fmt.Sprintf(`{"id":%d,"text":"yes"}`, id), status)
	}
	ack := func(id int64, state string) {
		f.call("POST", "/v1/ack", phone.Token, fmt.Sprintf(`{"ids":[%d],"state":%q}`, id, state), 204)
	}
	unseen := ask("1")
	seen := ask("2")
	ack(unseen, "received")
	ack(unseen, "read")
	if state, _ := f.b.status("key:"+key.ID, unseen); state.State != "superseded" {
		t.Fatal(state)
	}
	answer(unseen, 409)
	ack(seen, "received")
	current := ask("3")
	answer(seen, 409)
	answer(current, 204)
	ask("4")
	answer(current, 204) // A network retry of an accepted answer still succeeds.
	other := createTestKey(f, phone, "Other")
	id := ask("5")
	peerCall[Receipt](f, other.Key, "send_message", sendInput{Send: Send{Title: "t", Body: "b", Display: "live", Task: "deploy", Channel: "c"}})
	answer(id, 204)
}

func TestRevokeDeviceWithItsKeys(t *testing.T) {
	f := setup(t)
	lost := f.phone()
	pair := func() Session {
		s := Session{ID: random(8), Token: random(32), UserID: lost.UserID}
		if _, err := f.b.db.Exec("INSERT INTO devices(id,hash,user_id) VALUES(?,?,?)", s.ID, hash(s.Token), s.UserID); err != nil {
			t.Fatal(err)
		}
		return s
	}
	mine, old := pair(), pair()
	bad, good, kept := createTestKey(f, lost, "bad"), createTestKey(f, mine, "good"), createTestKey(f, old, "kept")
	var devices []Device
	json.Unmarshal([]byte(f.call("GET", "/v1/me/devices", mine.Token, "", 200)), &devices)
	for _, d := range devices {
		if d.Keys != 1 {
			t.Fatal(devices)
		}
	}
	f.call("DELETE", "/v1/me/devices/"+lost.ID+"?revoke_keys=1", mine.Token, "", 204)
	f.call("DELETE", "/v1/me/devices/"+old.ID, mine.Token, "", 204)
	send := func(key string, status int) { f.call("POST", "/v1/messages", key, `{"title":"t","body":"b"}`, status) }
	send(bad.Key, 401)
	send(good.Key, 202)
	send(kept.Key, 202)
	var keys []keyInfo
	json.Unmarshal([]byte(f.call("GET", "/v1/keys", mine.Token, "", 200)), &keys)
	if len(keys) != 2 {
		t.Fatal(keys)
	}
	for _, k := range keys {
		if k.Removed != (k.ID == kept.ID) {
			t.Fatal(keys)
		}
	}
}

func TestUserLimits(t *testing.T) {
	f := setup(t)
	phone, other := f.phone(), f.phone()
	key := createTestKey(f, phone, "k")
	for i := 1; i < maxKeys; i++ {
		f.call("POST", "/v1/keys", phone.Token, `{"name":"k"}`, 201)
	}
	f.call("POST", "/v1/keys", phone.Token, `{"name":"k"}`, 409)
	if _, err := f.b.db.Exec("INSERT INTO messages(agent,nonce,spec,created,expires,user_id,size) VALUES('x','x','{}',1,9999999999,?,?)", phone.UserID, maxStored-1000); err != nil {
		t.Fatal(err)
	}
	send := func(key, body, nonce string, status int) {
		f.call("POST", "/v1/messages", key, fmt.Sprintf(`{"title":"t","body":%q,"idempotency_key":%q}`, body, nonce), status)
	}
	send(key.Key, "fits", "1", 202)
	send(key.Key, strings.Repeat("a", 1000), "2", 429)
	send(key.Key, "fits", "1", 202)
	send(createTestKey(f, other, "o").Key, strings.Repeat("a", 1000), "3", 202)
	if n := count(t, f.b.db, "SELECT count(*) FROM messages WHERE nonce='2'"); n != 0 {
		t.Fatal("rejected message was stored")
	}
	// Many keys share one allowance, and one device cannot exhaust another's.
	drain := func(l *rate.Limiter) {
		l.SetLimit(0)
		l.AllowN(time.Now(), int(l.Tokens()))
	}
	var siblings []*apiKey
	for _, k := range f.b.keys {
		if k.user == phone.UserID {
			siblings = append(siblings, k)
		}
	}
	if siblings[0].account != siblings[1].account || siblings[0].limit == siblings[1].limit {
		t.Fatal("keys do not share the user's allowance")
	}
	drain(siblings[0].account)
	f.call("GET", "/v1/messages/1", key.Key, "", 429)
	f.call("GET", "/v1/keys", phone.Token, "", 200)
	drain(f.b.phones[phone.ID])
	f.call("GET", "/v1/keys", phone.Token, "", 429)
	f.call("GET", "/v1/keys", other.Token, "", 200)
}

func TestJunkCannotBlockPairing(t *testing.T) {
	f := setup(t)
	code, err := Grant(f.b.db)
	if err != nil {
		t.Fatal(err)
	}
	last := 0
	for range 40 {
		resp, err := http.Post(f.srv.URL+"/v1/pair", "application/json", strings.NewReader(`{"code":"x"}`))
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		last = resp.StatusCode
	}
	if last != 429 {
		t.Fatal(last)
	}
	f.call("POST", "/v1/pair", "", `{"code":"`+code+`"}`, 201)
}

func TestLiveConnectionLimit(t *testing.T) {
	f := setup(t)
	phone, other := f.phone(), f.phone()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	open := func(s Session) error {
		conn, _, err := websocket.Dial(ctx, "ws"+strings.TrimPrefix(f.srv.URL, "http")+"/v1/live", &websocket.DialOptions{
			HTTPHeader: http.Header{"Authorization": {"Bearer " + s.Token}}})
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { conn.CloseNow() })
		_, _, err = conn.Read(ctx)
		return err
	}
	for range maxLive {
		if err := open(phone); err != nil {
			t.Fatal(err)
		}
	}
	if err := open(phone); websocket.CloseStatus(err) != websocket.StatusTryAgainLater {
		t.Fatal(err)
	}
	if err := open(other); err != nil {
		t.Fatal(err)
	}
}
