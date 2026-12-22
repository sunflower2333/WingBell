package bell

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
)

var first = strings.Repeat("a", 32)
var second = strings.Repeat("b", 32)

type fixture struct {
	*testing.T
	b   *Bell
	srv *httptest.Server
}

func setup(t *testing.T) *fixture {
	db, e := Open(filepath.Join(t.TempDir(), "test.db"))
	if e != nil {
		t.Fatal(e)
	}
	t.Cleanup(func() { db.Close() })
	b, e := New(db, map[string]string{"alpha": first, "beta": second}, map[string]Provider{})
	if e != nil {
		t.Fatal(e)
	}
	srv := httptest.NewServer(b.Handler())
	t.Cleanup(srv.Close)
	return &fixture{t, b, srv}
}
func (f *fixture) call(method, path, key, body string, want int) string {
	f.Helper()
	req, _ := http.NewRequest(method, f.srv.URL+path, strings.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+key)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json, text/event-stream")
	resp, e := f.srv.Client().Do(req)
	if e != nil {
		f.Fatal(e)
	}
	defer resp.Body.Close()
	data, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != want {
		f.Fatalf("%s got %d: %s", path, resp.StatusCode, data)
	}
	return string(data)
}
func (f *fixture) phone() Session {
	code, err := Grant(f.b.db)
	if err != nil {
		f.Fatal(err)
	}
	payload := `{"code":"` + code + `","name":"test","platform":"android"}`
	raw := f.call("POST", "/v1/pair", "", payload, 201)
	f.call("POST", "/v1/pair", "", payload, 403)
	var s Session
	if json.Unmarshal([]byte(raw), &s) != nil || s.Token == "" {
		f.Fatal("missing credentials")
	}
	return s
}
func TestMCPToInbox(t *testing.T) {
	f := setup(t)
	d := f.phone()
	f.call("POST", "/mcp", d.Token, "{}", 401)
	f.call("GET", "/v1/messages", first, "", 401)
	f.call("POST", "/v1/messages", d.Token, "{}", 401)
	ctx, cancel := context.WithTimeout(t.Context(), 7*time.Second)
	defer cancel()
	c, _, e := websocket.Dial(ctx, "ws"+strings.TrimPrefix(f.srv.URL, "http")+"/v1/live", &websocket.DialOptions{HTTPHeader: http.Header{"Authorization": {"Bearer " + d.Token}}})
	if e != nil {
		t.Fatal(e)
	}
	defer c.CloseNow()
	check := func() {
		_, data, err := c.Read(ctx)
		if err != nil || !strings.Contains(string(data), "sync") {
			t.Fatalf("missing socket signal %v", err)
		}
	}
	check()
	rpc := func(m, params string) string {
		v := f.call("POST", "/mcp", first, `{"jsonrpc":"2.0","id":1,"method":"`+m+`","params":`+params+`}`, 200)
		if strings.Contains(v, `"isError":true`) || strings.Contains(v, `"error":`) {
			t.Fatal(v)
		}
		return v
	}
	rpc("initialize", `{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}`)
	tools := rpc("tools/list", "{}")
	for _, name := range []string{"send_message", "list_devices", "get_delivery_status"} {
		if !strings.Contains(tools, name) {
			t.Fatal(tools)
		}
	}
	payload := `{"name":"send_message","arguments":{"title":"ready","body":"**sample**","idempotency_key":"event-42"}}`
	rpc("tools/call", payload)
	check()
	if !strings.Contains(rpc("tools/call", payload), `"duplicate":true`) {
		t.Fatal("duplicate not recognized")
	}
	raw := f.call("GET", "/v1/messages?after=0", d.Token, "", 200)
	var messages []Message
	if json.Unmarshal([]byte(raw), &messages) != nil || len(messages) != 1 || messages[0].Agent != "alpha" || messages[0].Body != "**sample**" {
		t.Fatal(raw)
	}
	if f.call("GET", "/v1/messages?after=1", d.Token, "", 200) != "[]\n" {
		t.Fatal("cursor repeated a message")
	}
	for _, state := range []string{"received", "read", "received"} {
		f.call("POST", "/v1/ack", d.Token, `{"ids":[1],"state":"`+state+`"}`, 204)
	}
	if !strings.Contains(rpc("tools/call", `{"name":"get_delivery_status","arguments":{"id":1}}`), `"state":"read"`) {
		t.Fatal("state regressed")
	}
	f.call("GET", "/v1/messages/1", second, "", 404)
	f.call("DELETE", "/v1/device", d.Token, "", 204)
	f.call("GET", "/v1/messages", d.Token, "", 401)
}
func TestProviderFallbackAndPrivacy(t *testing.T) {
	for _, result := range []Result{Accepted, Rejected, Uncertain, Retry} {
		f := setup(t)
		d := f.phone()
		other := f.phone()
		var sent []string
		for _, provider := range []string{"xiaomi", "oppo", "huawei", "vivo", "honor", "fcm"} {
			f.b.providers[provider] = func(_ context.Context, token string, n Notice) Result {
				if n.Title != "WingBell" || n.Body != "New message" {
					t.Fatal("private payload leaked")
				}
				sent = append(sent, token)
				if token == "secondary" {
					return Accepted
				}
				return result
			}
		}
		f.call("PUT", "/v1/device", d.Token, `{"tokens":{"xiaomi":"primary","fcm":"secondary"}}`, 200)
		input := Send{Title: "secret", Body: "private", Device: d.ID, Nonce: "fixed"}
		receipt, e := f.b.send("alpha", input)
		if e != nil {
			t.Fatal(e)
		}
		input.Body = "different"
		if _, e = f.b.send("alpha", input); e == nil {
			t.Fatal("allowed conflicting reuse")
		}
		if all, e := f.b.inbox(other.ID, 0); e != nil || len(all) != 0 {
			t.Fatal("message crossed device boundary")
		}
		if _, e = f.b.db.Exec("UPDATE deliveries SET due=0"); e != nil {
			t.Fatal(e)
		}
		if ok, e := f.b.dispatch(t.Context()); !ok || e != nil {
			t.Fatal(e)
		}
		want := "primary"
		if result == Rejected {
			want += ",secondary"
		}
		if strings.Join(sent, ",") != want {
			t.Fatal(sent)
		}
		status, _ := f.b.status("alpha", receipt.ID)
		expected := map[Result]string{Accepted: "accepted", Rejected: "accepted", Retry: "queued", Uncertain: "unknown"}
		if status[0].State != expected[result] {
			t.Fatal(status)
		}
	}
}
func TestTTLAndAcknowledgmentCancelPush(t *testing.T) {
	f := setup(t)
	d := f.phone()
	f.call("POST", "/v1/messages", first, `{"title":"ping","body":"test"}`, 202)
	f.call("POST", "/v1/ack", d.Token, `{"ids":[1],"state":"received"}`, 204)
	f.b.db.Exec("UPDATE deliveries SET due=0")
	if ok, _ := f.b.dispatch(t.Context()); ok {
		t.Fatal("pushed even after receipt")
	}
	f.b.db.Exec("UPDATE messages SET expires=0")
	if list, _ := f.b.inbox(d.ID, 0); len(list) > 0 {
		t.Fatal("expired message")
	}
}
