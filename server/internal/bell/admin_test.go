package bell

import (
	"encoding/json"
	"github.com/sunflower2333/WingBell/server/internal/update"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
)

func TestUpdateAccess(t *testing.T) {
	f := setup(t)
	if err := f.b.configureAdmin(adminSecret); err != nil {
		t.Fatal(err)
	}
	f.b.Updates = update.New("v1.0.0", t.TempDir(), nil)
	srv := httptest.NewServer(f.b.Handler())
	defer srv.Close()
	withUpdate := &fixture{t, f.b, srv}
	ordinary := withUpdate.phone()
	admin := loginDevice(t, withUpdate)
	const path = "/v1/admin/update"
	for _, method := range []string{"GET", "POST"} {
		withUpdate.call(method, path, "", "", 401)
		withUpdate.call(method, path, first, "", 401)
		withUpdate.call(method, path, ordinary.Token, "", 403)
	}
	withUpdate.call("POST", path, admin.Token, "", 409)
	if !strings.Contains(withUpdate.call("GET", path, admin.Token, "", 200), "unsupported") {
		t.Fatal("unsupported platform")
	}
}

const adminSecret = "0123456789abcdef0123456789abcdef"

func loginDevice(t *testing.T, f *fixture) Session {
	t.Helper()
	code, err := AdminGrant(f.b.db, adminSecret)
	if err != nil {
		t.Fatal(err)
	}
	data := f.call("POST", "/v1/pair", "", payload(code), 201)
	var session Session
	if json.Unmarshal([]byte(data), &session) != nil || session.Token == "" || !strings.Contains(data, `"admin":true`) {
		t.Fatal("login failed")
	}
	return session
}
func TestManageKeys(t *testing.T) {
	file := filepath.Join(t.TempDir(), "persist.db")
	var admin Session
	var f *fixture
	start := func() func() {
		db, e := Open(file)
		if e != nil {
			t.Fatal(e)
		}
		b, e := NewWithAdmin(db, nil, nil, adminSecret)
		if e != nil {
			t.Fatal(e)
		}

		f = &fixture{t, b, httptest.NewServer(b.Handler())}
		return func() { f.srv.Close(); db.Close() }
	}
	stop := start()
	admin = loginDevice(t, f)
	f.call("GET", "/keys", "", "", 404)
	f.call("GET", "/v1/devices", "", "", 401)
	f.call("POST", "/v1/admin/keys", admin.Token, `{"name":" "}`, 400)
	f.call("POST", "/v1/admin/keys", admin.Token, `{"name":"Name","key":"fixed"}`, 400)
	var created struct{ ID, Key string }
	create := func() {
		raw := f.call("POST", "/v1/admin/keys", admin.Token, `{"name":"Work"}`, 201)
		if json.Unmarshal([]byte(raw), &created) != nil || created.ID == "" || len(created.Key) < 64 {
			t.Fatal("missing key")
		}
	}
	create()
	var stored string
	if err := f.b.db.QueryRow("SELECT digest FROM api_keys WHERE id=?", created.ID).Scan(&stored); err != nil || stored != hash(created.Key) {
		t.Fatal("expected digest only")
	}
	list := f.call("GET", "/v1/admin/keys", admin.Token, "", 200)
	if strings.Contains(list, stored) || strings.Contains(list, created.Key) || !strings.Contains(list, "Work") {
		t.Fatal("unsafe key list")
	}
	const call = `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_devices","arguments":{}}}`
	check := func(code int) {
		f.call("GET", "/v1/devices", created.Key, "", code)
		raw := f.call("POST", "/mcp", created.Key, call, code)
		if code == 200 && !strings.Contains(raw, "structuredContent") {
			t.Fatal("MCP missing result")
		}
	}
	check(200)
	f.phone()
	raw := f.call("POST", "/v1/messages", created.Key, `{"title":"Title","body":"Body"}`, 202)
	if !strings.Contains(raw, `"id":1`) {
		t.Fatal("message missing")
	}
	stop()
	stop = start()
	check(200)
	f.call("DELETE", "/v1/admin/keys/"+created.ID, admin.Token, "", 204)
	check(401)
	stop()
	stop = start()
	defer stop()
	check(401)
	create()
	check(200)
	f.call("GET", "/v1/messages/1", created.Key, "", 404)
}
func TestLegacyRevocation(t *testing.T) {
	f := setup(t)
	if err := f.b.configureAdmin(adminSecret); err != nil {
		t.Fatal(err)
	}
	admin := loginDevice(t, f)
	f.call("DELETE", "/v1/admin/keys/env-"+hash(first)[:16], admin.Token, "", 204)
	f.call("GET", "/v1/devices", first, "", 401)
	f.call("GET", "/v1/devices", second, "", 200)
	b, err := New(f.b.db, map[string]string{"alpha": first}, nil)
	if err != nil || len(b.keys) != 0 {
		t.Fatal("legacy key reactivated")
	}
}

func TestAdminAccess(t *testing.T) {
	f := setup(t)
	ordinary := f.phone()
	f.call("POST", "/v1/pair", "", payload(adminSecret), 403)
	if f.b.configureAdmin("short") == nil || f.b.configureAdmin(first) == nil {
		t.Fatal("unsafe admin token")
	}
	if err := f.b.configureAdmin(adminSecret); err != nil {
		t.Fatal(err)
	}
	f.call("POST", "/v1/pair", "", payload(first), 403)
	f.call("POST", "/v1/pair", "", payload(ordinary.Token), 403)
	f.call("POST", "/v1/pair", "", `{"name":"App","platform":"ios","admin":true}`, 400)
	f.call("GET", "/v1/admin/keys", first, "", 401)
	f.call("GET", "/v1/admin/keys", adminSecret, "", 401)
	f.call("GET", "/v1/admin/keys", ordinary.Token, "", 403)
	f.call("POST", "/v1/admin/keys", ordinary.Token, `{"name":"blocked"}`, 403)
	f.call("DELETE", "/v1/admin/keys/x", ordinary.Token, "", 403)
	admin := loginDevice(t, f)
	f.call("GET", "/v1/admin/keys", admin.Token, "", 200)
	f.call("GET", "/v1/devices", admin.Token, "", 401)
	f.call("GET", "/v1/messages", admin.Token, "", 200)
	f.call("DELETE", "/v1/device", admin.Token, "", 204)
	f.call("GET", "/v1/admin/keys", admin.Token, "", 401)
	admin = loginDevice(t, f)
	b, err := NewWithAdmin(f.b.db, nil, nil, strings.Repeat("z", 64))
	if err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer(b.Handler())
	defer srv.Close()
	updated := &fixture{t, b, srv}
	updated.call("GET", "/v1/admin/keys", admin.Token, "", 403)
	updated.call("GET", "/v1/messages", admin.Token, "", 200)
	updated.call("POST", "/v1/pair", "", payload(adminSecret), 403)
}

func payload(code string) string {
	body, _ := json.Marshal(Pair{Code: code, Name: "Phone", Platform: "android"})
	return string(body)
}

func TestPairingManagement(t *testing.T) {
	f := setup(t)
	if err := f.b.configureAdmin(adminSecret); err != nil {
		t.Fatal(err)
	}
	adminCode, err := AdminGrant(f.b.db, adminSecret)
	if err != nil {
		t.Fatal(err)
	}
	var admin Session
	data := f.call("POST", "/v1/pair", "", payload(adminCode), 201)
	if json.Unmarshal([]byte(data), &admin) != nil || !admin.Admin {
		t.Fatal("admin code did not grant the role")
	}
	f.call("POST", "/v1/pair", "", payload(adminCode), 403)
	const codes = "/v1/admin/codes"
	create := func() grantInfo {
		data := f.call("POST", codes, admin.Token, `{"name":"Phone"}`, 201)
		var v grantInfo
		if json.Unmarshal([]byte(data), &v) != nil || v.Code == "" || v.ID == "" || v.Admin || v.Expires <= now() {
			t.Fatal("wrong code")
		}
		return v
	}
	f.call("POST", codes, admin.Token, `{"name":"Elevate","admin":true}`, 400)
	firstCode := create()
	list := f.call("GET", codes, admin.Token, "", 200)
	if !strings.Contains(list, firstCode.ID) || strings.Contains(list, firstCode.Code) {
		t.Fatal("bad listing")
	}
	data = f.call("POST", "/v1/pair", "", payload(firstCode.Code), 201)
	var ordinary Session
	if json.Unmarshal([]byte(data), &ordinary) != nil || !strings.Contains(data, `"admin":false`) {
		t.Fatal("ordinary role missing")
	}
	f.call("POST", "/v1/pair", "", payload(firstCode.Code), 403)
	f.call("GET", codes, ordinary.Token, "", 403)
	f.call("POST", codes, ordinary.Token, "{}", 403)
	v := create()
	f.call("DELETE", codes+"/"+v.ID, ordinary.Token, "", 403)
	f.call("DELETE", codes+"/"+v.ID, admin.Token, "", 204)
	f.call("POST", "/v1/pair", "", payload(v.Code), 403)
	if list := f.call("GET", codes, admin.Token, "", 200); strings.TrimSpace(list) != "[]" {
		t.Fatal("spent code listed")
	}
	expired := create()
	if _, err := f.b.db.Exec("UPDATE grants SET expires=0"); err != nil {
		t.Fatal(err)
	}
	f.call("POST", "/v1/pair", "", payload(expired.Code), 403)
}

func TestAdminQR(t *testing.T) {
	f := setup(t)
	if err := f.b.configureAdmin(adminSecret); err != nil {
		t.Fatal(err)
	}
	f.call("POST", "/v1/pair", "", payload(adminSecret), 403)
	initial, err := f.b.BootstrapCode()
	if err != nil || initial == "" {
		t.Fatal("initial QR missing")
	}
	code, err := f.b.BootstrapCode()
	if err != nil || code == "" || code == initial {
		t.Fatal("expected fresh QR")
	}
	f.call("POST", "/v1/pair", "", payload(initial), 403)
	results := make(chan bool, 8)
	for i := 0; i < 8; i++ {
		go func() {
			v, e := f.b.pair(Pair{Code: code, Name: "Phone", Platform: "android"})
			results <- e == nil && v.Admin && v.Token != ""
		}()
	}
	count := 0
	for i := 0; i < 8; i++ {
		if <-results {
			count++
		}
	}
	if count != 1 {
		t.Fatalf("expected one admin, got %d", count)
	}
	if code, err = f.b.BootstrapCode(); err != nil || code != "" {
		t.Fatal("extra QR after enrollment")
	}
}
