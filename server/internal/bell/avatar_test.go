package bell

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestAvatarScopeAndRetry(t *testing.T) {
	f := setup(t)
	d := f.ownerPhone()
	send := func(key, channel, avatar, nonce string) Receipt {
		t.Helper()
		got, err := f.b.send(ownerID, key, Send{Channel: channel, Avatar: avatar, Nonce: nonce, Title: "Build", Body: "Ready"})
		if err != nil {
			t.Fatal(err)
		}
		return got
	}
	send("alpha", "build", "rocket", "one")
	second := send("alpha", " build ", "", "two")
	send("alpha", "other", "", "three")
	send("beta", "build", "", "four")
	send("alpha", "build", "fox", "five")
	send("alpha", "build", "", "six")
	if r := send("alpha", "build", "", "two"); !r.Duplicate || r.ID != second.ID {
		t.Fatal("retry changed")
	}
	if _, err := f.b.send(ownerID, "alpha", Send{Channel: "build", Nonce: "two", Avatar: "cat", Title: "Build", Body: "Ready"}); err == nil {
		t.Fatal("changed retry accepted")
	}
	send("alpha", "build", "initial", "seven")
	send("alpha", "build", "", "eight")
	out, err := f.b.inbox(d.ID, 0)
	want := []string{"rocket", "rocket", "", "", "fox", "fox", "initial", "initial"}
	if err != nil || len(out) != len(want) {
		t.Fatalf("inbox length %d, %v", len(out), err)
	}
	for i, m := range out {
		if m.Avatar != want[i] {
			t.Errorf("message %d avatar %q, want %q", i, m.Avatar, want[i])
		}
	}
	if _, err := f.b.db.Exec("DELETE FROM messages"); err != nil {
		t.Fatal(err)
	}
	var n int
	if err := f.b.db.QueryRow("SELECT COUNT(*) FROM message_avatars").Scan(&n); err != nil || n != 0 {
		t.Fatalf("orphan avatars %d, %v", n, err)
	}
}

func TestAvatarInputAndMCP(t *testing.T) {
	f := setup(t)
	d := f.ownerPhone()
	list := f.call("POST", "/mcp", first, `{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}`, 200)
	if !strings.Contains(list, `"avatar"`) || !strings.Contains(list, `"enum"`) {
		t.Fatal("no avatar enum")
	}
	for _, name := range avatarNames {
		if !strings.Contains(list, `"`+name+`"`) {
			t.Errorf("missing %s", name)
		}
	}
	for _, v := range []string{"https://invalid.example/logo.png", "file:///private", "../../file", "data:image/png;base64,AAAA", "<svg/>", "fox\u200b", "🐱", "FOX", " fox ", strings.Repeat("a", 1024)} {
		if _, err := f.b.send(ownerID, "alpha", Send{Title: "Test", Body: "Text", Avatar: v}); err == nil {
			t.Fatal("invalid preset accepted")
		}
	}
	payload := func(icon string) string {
		data, _ := json.Marshal(Send{Title: "Build", Body: "Ready", Avatar: icon})
		return f.call("POST", "/mcp", first, `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"send_message","arguments":`+string(data)+`}}`, 200)
	}
	if result := payload("https://invalid.example/"); !strings.Contains(result, `"error":`) && !strings.Contains(result, `"isError":true`) {
		t.Fatal("MCP accepted a link")
	}
	f.call("POST", "/v1/messages", first, `{"title":"Test","body":"Text","avatar":"ftp://invalid.example"}`, 400)
	payload("owl")
	out, err := f.b.inbox(d.ID, 0)
	if err != nil || len(out) != 1 || out[0].Avatar != "owl" {
		t.Fatalf("unexpected deliveries %d, %v", len(out), err)
	}
}
