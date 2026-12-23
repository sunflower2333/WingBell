package bell

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
)

const mine = "/v1/me/devices"

func (f *fixture) memberPath(admin Session, name string) string {
	var u userInfo
	raw := f.call("POST", "/v1/admin/users", admin.Token, `{"name":"`+name+`"}`, 201)
	if json.Unmarshal([]byte(raw), &u) != nil || u.ID == "" {
		f.Fatal(raw)
	}
	return "/v1/admin/users/" + u.ID
}

func (f *fixture) invite(admin Session, path string) grantInfo {
	var g grantInfo
	raw := f.call("POST", path, admin.Token, "", 201)
	if json.Unmarshal([]byte(raw), &g) != nil || g.Code == "" {
		f.Fatal(raw)
	}
	return g
}

func (f *fixture) redeem(g grantInfo) Session {
	var d Session
	raw := f.call("POST", "/v1/pair", "", `{"code":"`+g.Code+`"}`, 201)
	if json.Unmarshal([]byte(raw), &d) != nil || d.ID == "" || d.Admin {
		f.Fatal(raw)
	}
	return d
}

func (f *fixture) watchDisconnect(d Session) func() {
	ctx, cancel := context.WithTimeout(f.Context(), 5*time.Second)
	defer cancel()
	c, _, err := websocket.Dial(ctx, "ws"+strings.TrimPrefix(f.srv.URL, "http")+"/v1/live", &websocket.DialOptions{HTTPHeader: http.Header{"Authorization": {"Bearer " + d.Token}}})
	if err != nil {
		f.Fatal(err)
	}
	f.Cleanup(func() { c.CloseNow() })
	if _, _, err := c.Read(ctx); err != nil {
		f.Fatal(err)
	}
	return func() {
		ctx, cancel := context.WithTimeout(f.Context(), 2*time.Second)
		defer cancel()
		if _, _, err := c.Read(ctx); err == nil || ctx.Err() != nil {
			f.Fatalf("socket was not closed promptly: %v", err)
		}
	}
}

func TestDeviceScopeAndRevocation(t *testing.T) {
	f := setup(t)
	admin := f.ownerPhone()
	a, b := f.memberPath(admin, "A"), f.memberPath(admin, "B")
	current := f.redeem(f.invite(admin, a+"/codes"))
	other := f.redeem(f.invite(admin, a+"/codes"))
	foreign := f.redeem(f.invite(admin, b+"/codes"))
	f.call("GET", mine, first, "", 401)
	f.call("GET", a+"/devices", current.Token, "", 403)
	f.call("GET", "/v1/admin/users/owner/devices", admin.Token, "", 404)
	f.call("DELETE", mine+"/"+current.ID, current.Token, "", 409)
	f.call("DELETE", mine+"/"+foreign.ID, current.Token, "", 404)
	f.call("DELETE", a+"/devices/"+foreign.ID, admin.Token, "", 404)
	f.call("POST", a+"/devices/"+foreign.ID+"/replacement-code", admin.Token, "", 404)
	f.call("POST", a+"/devices/"+other.ID+"/replacement-code", current.Token, "", 403)
	raw := f.call("GET", mine, current.Token, "", 200)
	if raw != f.call("GET", a+"/devices", admin.Token, "", 200) {
		t.Fatal("inconsistent device scope")
	}
	var devices []map[string]any
	if json.Unmarshal([]byte(raw), &devices) != nil || len(devices) != 2 {
		t.Fatal(raw)
	}
	for i, id := range []string{other.ID, current.ID} {
		if len(devices[i]) != 2 || devices[i]["id"] != id || devices[i]["created_at"].(float64) <= 0 {
			t.Fatal(raw)
		}
	}
	unused := f.invite(admin, a+"/devices/"+other.ID+"/replacement-code")
	closed := f.watchDisconnect(other)
	f.call("DELETE", mine+"/"+other.ID, current.Token, "", 204)
	closed()
	f.call("POST", "/v1/pair", "", payload(unused.Code), 403)
	f.call("GET", mine, other.Token, "", 401)
	if strings.Contains(f.call("GET", mine, current.Token, "", 200), other.ID) {
		t.Fatal("peer not removed")
	}
	f.call("DELETE", a+"/devices/"+current.ID, admin.Token, "", 204)
	f.call("GET", mine, current.Token, "", 401)
	if strings.TrimSpace(f.call("GET", a+"/devices", admin.Token, "", 200)) != "[]" {
		t.Fatal("expected no remaining devices")
	}
	f.call("GET", mine, foreign.Token, "", 200)
}

func TestDeviceReplacement(t *testing.T) {
	f := setup(t)
	admin := f.ownerPhone()
	user := f.memberPath(admin, "A")
	old := f.redeem(f.invite(admin, user+"/codes"))
	other := f.redeem(f.invite(admin, user+"/codes"))
	path := user + "/devices/" + old.ID + "/replacement-code"
	firstCode := f.invite(admin, path)
	second := f.invite(admin, path)
	if second.Replaces != old.ID || !strings.Contains(f.call("GET", user+"/codes", admin.Token, "", 200), old.ID) {
		t.Fatal("missing replacement target")
	}
	f.call("POST", "/v1/pair", "", payload(firstCode.Code), 403)
	f.call("DELETE", user+"/codes/"+second.ID, admin.Token, "", 204)
	f.call("POST", "/v1/pair", "", payload(second.Code), 403)
	expired := f.invite(admin, path)
	if _, err := f.b.db.Exec("UPDATE grants SET expires=0 WHERE hash=?", hash(expired.Code)); err != nil {
		t.Fatal(err)
	}
	f.call("POST", "/v1/pair", "", payload(expired.Code), 403)
	g := f.invite(admin, path)
	if _, err := f.b.db.Exec("CREATE TRIGGER block_delete BEFORE DELETE ON devices BEGIN SELECT RAISE(ABORT,'fail'); END"); err != nil {
		t.Fatal(err)
	}
	f.call("POST", "/v1/pair", "", payload(g.Code), 403)
	if _, err := f.b.db.Exec("DROP TRIGGER block_delete"); err != nil {
		t.Fatal(err)
	}
	check := func(d Session) {
		var devices []Device
		raw := f.call("GET", mine, d.Token, "", 200)
		if json.Unmarshal([]byte(raw), &devices) != nil || len(devices) != 2 || !strings.Contains(raw, d.ID) || !strings.Contains(raw, other.ID) {
			t.Fatal(raw)
		}
		var users []userInfo
		raw = f.call("GET", "/v1/admin/users", admin.Token, "", 200)
		if json.Unmarshal([]byte(raw), &users) != nil || len(users) != 1 || users[0].Devices != 2 {
			t.Fatal(raw)
		}
	}
	check(old)
	closed := f.watchDisconnect(old)
	next := f.redeem(g)
	closed()
	if next.ID == old.ID || next.UserID != old.UserID {
		t.Fatal("incorrect replacement")
	}
	check(next)
	f.call("GET", mine, old.Token, "", 401)
	f.call("POST", "/v1/pair", "", payload(g.Code), 403)
	f.call("GET", mine, other.Token, "", 200)
}
