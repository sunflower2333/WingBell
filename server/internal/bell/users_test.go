package bell

import (
	"database/sql"
	"encoding/json"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
)

func TestUserIsolation(t *testing.T) {
	f := setup(t)
	admin := f.ownerPhone()
	const users = "/v1/admin/users"
	const keys = "/v1/keys"
	create := func(name string) string {
		var user userInfo
		res := f.call("POST", users, admin.Token, `{"name":"`+name+`"}`, 201)
		if json.Unmarshal([]byte(res), &user) != nil || user.ID == "" || user.Name != name {
			t.Fatal(res)
		}
		return users + "/" + user.ID
	}
	a, b := create("Anna"), create("Bob")
	f.call("POST", users, admin.Token, `{"name":"Anna"}`, 409)
	f.call("POST", users, admin.Token, `{"name":"C","admin":true}`, 400)
	f.call("DELETE", users+"/owner", admin.Token, "", 404)
	issue := func(path string) grantInfo {
		raw := f.call("POST", path+"/codes", admin.Token, "", 201)
		var grant grantInfo
		if json.Unmarshal([]byte(raw), &grant) != nil || len(grant.Code) != 32 || grant.Admin {
			t.Fatal(raw)
		}
		if !strings.Contains(f.call("GET", path+"/codes", admin.Token, "", 200), grant.Code) {
			t.Fatal("missing active invite")
		}
		return grant
	}
	redeem := func(path string) Session {
		grant := issue(path)
		raw := f.call("POST", "/v1/pair", "", payload(grant.Code), 201)
		var s Session
		if json.Unmarshal([]byte(raw), &s) != nil || s.Admin || users+"/"+s.UserID != path {
			t.Fatal(raw)
		}
		f.call("POST", "/v1/pair", "", payload(grant.Code), 403)
		if strings.Contains(f.call("GET", path+"/codes", admin.Token, "", 200), grant.Code) {
			t.Fatal("spent invite")
		}
		return s
	}
	anna := redeem(a)
	secondPhone := redeem(a)
	bob := redeem(b)
	f.call("GET", users, anna.Token, "", 403)
	f.call("POST", a+"/codes", anna.Token, "", 403)
	f.call("DELETE", b, anna.Token, "", 403)
	f.call("GET", a+"/codes", bob.Token, "", 403)
	f.call("GET", keys, first, "", 401)
	f.call("POST", keys, bob.Token, `{"name":"X","user_id":"owner"}`, 400)
	type secret struct{ ID, Key string }
	newKey := func(s Session) secret {
		var k secret
		raw := f.call("POST", keys, s.Token, `{"name":"Personal"}`, 201)
		if json.Unmarshal([]byte(raw), &k) != nil || k.Key == "" {
			t.Fatal(raw)
		}
		return k
	}
	ak, bk, root := newKey(anna), newKey(bob), newKey(admin)
	for _, p := range []struct {
		s      Session
		own    secret
		others []secret
	}{{anna, ak, []secret{bk, root}}, {secondPhone, ak, []secret{bk, root}}, {bob, bk, []secret{ak, root}}, {admin, root, []secret{ak, bk}}} {
		list := f.call("GET", keys, p.s.Token, "", 200)
		if !strings.Contains(list, p.own.ID) || strings.Contains(list, p.own.Key) {
			t.Fatal("incorrect key list")
		}
		for _, other := range p.others {
			if strings.Contains(list, other.ID) {
				t.Fatal("foreign key visible")
			}
			f.call("DELETE", keys+"/"+other.ID, p.s.Token, "", 404)
		}
	}
	f.call("DELETE", "/v1/admin/keys/"+ak.ID, admin.Token, "", 404)
	const devicesRPC = `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_devices","arguments":{}}}`
	f.call("GET", "/v1/devices", ak.Key, "", 404)
	f.call("GET", "/v1/me/devices", ak.Key, "", 401)
	f.call("GET", a+"/devices", ak.Key, "", 401)
	for _, rpc := range []string{devicesRPC, `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"send_message","arguments":{"title":"Target","body":"private","device_id":"` + anna.ID + `"}}}`} {
		data := f.call("POST", "/mcp", ak.Key, rpc, 200)
		if !strings.Contains(data, `"error"`) && !strings.Contains(data, `"isError":true`) {
			t.Fatal("obsolete device requests must be rejected", data)
		}
	}
	f.call("POST", "/v1/messages", bk.Key, `{"title":"Denied","body":"bad","device_id":"`+anna.ID+`"}`, 400)
	raw := f.call("POST", "/mcp", ak.Key, `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"send_message","arguments":{"title":"Own","body":"private"}}}`, 200)
	if !strings.Contains(raw, "structuredContent") {
		t.Fatal(raw)
	}
	for _, s := range []Session{anna, secondPhone, bob, admin} {
		data := f.call("GET", "/v1/messages", s.Token, "", 200)
		if strings.Contains(data, "private") != (s.UserID == anna.UserID) {
			t.Fatal("unexpected delivery", data)
		}
	}
	f.call("GET", "/v1/messages/1", bk.Key, "", 404)
	if data := f.call("GET", "/v1/messages/1", ak.Key, "", 200); strings.TrimSpace(data) != `{"state":"queued"}` {
		t.Fatal(data)
	}
	f.call("POST", "/v1/ack", secondPhone.Token, `{"ids":[1],"state":"read"}`, 204)
	if data := f.call("GET", "/v1/messages/1", ak.Key, "", 200); strings.TrimSpace(data) != `{"state":"read"}` {
		t.Fatal(data)
	}
	unused := issue(a)
	f.call("DELETE", b+"/codes/"+unused.ID, admin.Token, "", 404)
	f.call("DELETE", a, admin.Token, "", 204)
	for _, s := range []Session{anna, secondPhone} {
		f.call("GET", keys, s.Token, "", 401)
	}
	f.call("GET", "/v1/messages/1", ak.Key, "", 401)
	f.call("POST", "/v1/pair", "", payload(unused.Code), 403)
	f.call("GET", "/v1/messages/1", bk.Key, "", 404)
	f.call("DELETE", keys+"/"+bk.ID, bob.Token, "", 204)
	f.call("GET", "/v1/messages/1", bk.Key, "", 401)
	if strings.Contains(f.call("GET", users, admin.Token, "", 200), "Anna") {
		t.Fatal("deleted user listed")
	}
}

func TestRepairedPushInstallation(t *testing.T) {
	f := setup(t)
	firstDevice, otherDevice, newDevice := f.phone(), f.phone(), f.phone()
	f.call("PUT", "/v1/device", firstDevice.Token, `{"tokens":{"oppo":"same-install","fcm":"old-fallback"},"private":false}`, 200)
	f.call("PUT", "/v1/device", otherDevice.Token, `{"tokens":{"oppo":"other-install"}}`, 200)
	f.call("PUT", "/v1/device", newDevice.Token, `{"tokens":{"oppo":"same-install"}}`, 200)
	for _, tc := range []struct{ device, want string }{
		{firstDevice.ID, "{}"},
		{otherDevice.ID, `{"oppo":"other-install"}`},
		{newDevice.ID, `{"oppo":"same-install"}`},
	} {
		var tokens string
		var private bool
		if err := f.b.db.QueryRow("SELECT tokens, private FROM devices WHERE id=?", tc.device).Scan(&tokens, &private); err != nil || tokens != tc.want || !private {
			t.Fatalf("registration mismatch for %s: %v", tc.device, err)
		}
	}
}

func TestLegacyUsers(t *testing.T) {
	path := filepath.Join(t.TempDir(), "old.db")
	old, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer old.Close()
	// Model the pre-user schema, including the two obsolete NOT NULL fields.
	if _, err = old.Exec(`CREATE TABLE devices (
 id TEXT PRIMARY KEY, name TEXT NOT NULL, hash TEXT UNIQUE NOT NULL, platform TEXT NOT NULL,
 tokens TEXT NOT NULL DEFAULT '{}', private INTEGER NOT NULL DEFAULT 1);` + schema); err != nil {
		t.Fatal(err)
	}
	if _, err = old.Exec(`INSERT INTO devices(id,name,hash,platform) VALUES('a','A',?,'ios'),('b','B',?,'android')`, hash("devA"), hash("devB")); err != nil {
		t.Fatal(err)
	}
	if _, err = old.Exec("INSERT INTO admin_devices VALUES('a',?)", hash(adminSecret)); err != nil {
		t.Fatal(err)
	}
	if _, err = old.Exec("INSERT INTO api_keys VALUES('legacy','Old',?,10)", hash(first)); err != nil {
		t.Fatal(err)
	}
	old.Close()
	var pending grantInfo
	var uid string
	for i := 0; i < 2; i++ {
		db, err := Open(path)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { db.Close() })
		b, err := NewWithAdmin(db, nil, nil, adminSecret)
		if err != nil {
			t.Fatal(err)
		}
		srv := httptest.NewServer(b.Handler())
		t.Cleanup(srv.Close)
		if !b.isAdmin("a") || b.isAdmin("b") {
			t.Fatal("legacy roles changed")
		}
		f := &fixture{t, b, srv}
		if raw := f.call("GET", mine, "devB", "", 200); strings.TrimSpace(raw) != `[{"id":"b","created_at":0}]` {
			t.Fatal("unexpected legacy metadata", raw)
		}
		if !strings.Contains(f.call("GET", "/v1/keys", "devA", "", 200), "Old") || strings.Contains(f.call("GET", "/v1/keys", "devB", "", 200), "Old") {
			t.Fatal("migration leaked keys")
		}
		list := f.call("GET", "/v1/admin/users", "devA", "", 200)
		var users []userInfo
		if json.Unmarshal([]byte(list), &users) != nil || len(users) != 1 || users[0].Devices != 1 {
			t.Fatal(list)
		}
		if i == 0 {
			uid = users[0].ID
			raw := f.call("POST", "/v1/admin/users/"+uid+"/codes", "devA", "", 201)
			if json.Unmarshal([]byte(raw), &pending) != nil || pending.Code == "" {
				t.Fatal("grant missing")
			}
		} else {
			url := "/v1/admin/users/" + uid + "/codes"
			if !strings.Contains(f.call("GET", url, "devA", "", 200), pending.Code) {
				t.Fatal("lost code after restart")
			}
			f.call("DELETE", url+"/"+pending.ID, "devA", "", 204)
			f.call("POST", "/v1/pair", "", payload(pending.Code), 403)
			next := f.redeem(f.invite(Session{Token: "devA"}, url))
			var name, platform string
			if err := db.QueryRow("SELECT name,platform FROM devices WHERE id=?", next.ID).Scan(&name, &platform); err != nil || name != "" || platform != "" {
				t.Fatal("legacy insertion retained device metadata", err)
			}
		}
		srv.Close()
		db.Close()
	}
}
