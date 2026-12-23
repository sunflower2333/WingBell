package bell

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"image"
	"image/jpeg"
	"image/png"
	"strings"
	"testing"
)

func TestSetAvatarMCPAndIncrementalSync(t *testing.T) {
	f := setup(t)
	d := f.ownerPhone()
	other := f.redeem(f.invite(d, f.memberPath(d, "Another")+"/codes"))
	for _, key := range []string{first, second} {
		f.call("POST", "/v1/messages", key, `{"title":"Build","body":"ok","channel":"build","avatar":"owl"}`, 202)
	}
	var img bytes.Buffer
	if err := jpeg.Encode(&img, image.NewGray(image.Rect(0, 0, 360, 240)), nil); err != nil {
		t.Fatal(err)
	}
	data, _ := json.Marshal(avatarInput{Channel: " build ", Image: base64.StdEncoding.EncodeToString(img.Bytes())})
	call := `{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"set_avatar","arguments":` + string(data) + `}}`
	for _, updated := range []bool{true, false} {
		raw := f.call("POST", "/mcp", first, call, 200)
		if !strings.Contains(raw, fmt.Sprintf(`"updated":%t`, updated)) || strings.Contains(raw, "png:") {
			t.Fatal("unexpected set_avatar result")
		}
	}
	read := func(token string, after, rev int64) inboxPage {
		t.Helper()
		path := fmt.Sprintf("/v1/messages?after=%d&avatar_after=%d", after, rev)
		var page inboxPage
		if err := json.Unmarshal([]byte(f.call("GET", path, token, "", 200)), &page); err != nil {
			t.Fatal(err)
		}
		return page
	}
	page := read(d.Token, 2, 0)
	if len(page.Messages) != 0 || len(page.Avatars) != 1 || len(page.Refs) != 2 {
		t.Fatal("unexpected messages or avatar backfill")
	}
	change := page.Avatars[0]
	if page.Refs[1] != change.Ref || page.Refs[2] == change.Ref || len(change.Ref) != 64 {
		t.Fatal("channel override leaked across keys")
	}
	raw, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(change.Avatar, "png:"))
	if err != nil {
		t.Fatal(err)
	}
	square, err := png.Decode(bytes.NewReader(raw))
	if err != nil || square.Bounds() != image.Rect(0, 0, 128, 128) {
		t.Fatal("invalid thumbnail")
	}
	if len(read(other.Token, 0, 0).Avatars) != 0 || len(read(d.Token, 2, change.Revision).Avatars) != 0 {
		t.Fatal("leaked or repeated thumbnail")
	}
	f.call("POST", "/v1/messages", first, `{"title":"More","body":"ok","channel":"build"}`, 202)
	next := read(d.Token, 2, change.Revision)
	if len(next.Messages) != 1 || next.Messages[0].AvatarRef != change.Ref || len(next.Avatars) != 0 {
		t.Fatal("future message lost its reference")
	}
	if _, err := f.b.setAvatar(ownerID, "alpha", avatarInput{Channel: "build", Avatar: "initial"}); err != nil {
		t.Fatal(err)
	}
	next = read(d.Token, 3, change.Revision)
	if len(next.Avatars) != 1 || next.Avatars[0].Avatar != "initial" || next.Avatars[0].Ref != change.Ref || len(next.Refs) != 0 {
		t.Fatal("reset failed")
	}
	legacy := f.call("GET", "/v1/messages", d.Token, "", 200)
	if !strings.HasPrefix(legacy, "[") || strings.Contains(legacy, "avatar_ref") || strings.Contains(legacy, "png:") {
		t.Fatal("legacy response changed")
	}
	f.call("GET", "/v1/messages?avatar_after=-1", d.Token, "", 400)
}

func TestCustomAvatarLimitAllowsReplacementAndReset(t *testing.T) {
	f := setup(t)
	var data bytes.Buffer
	if err := png.Encode(&data, image.NewRGBA(image.Rect(0, 0, 4, 4))); err != nil {
		t.Fatal(err)
	}
	encoded := base64.StdEncoding.EncodeToString(data.Bytes())
	add := func(i int) error {
		_, err := f.b.setAvatar(ownerID, "alpha", avatarInput{Channel: fmt.Sprint(i), Image: encoded})
		return err
	}
	for i := range 64 {
		if err := add(i); err != nil {
			t.Fatal(err)
		}
	}
	if add(64) == nil || add(0) != nil {
		t.Fatal("custom image limit not enforced for new slots only")
	}
	if _, err := f.b.setAvatar(ownerID, "alpha", avatarInput{Channel: "0", Avatar: "initial"}); err != nil {
		t.Fatal(err)
	}
	if err := add(64); err != nil {
		t.Fatal(err)
	}
}

func TestAvatarValidationAndPaging(t *testing.T) {
	f := setup(t)
	d := f.ownerPhone()
	for _, in := range []avatarInput{
		{Channel: "a"}, {Channel: "  ", Avatar: "cat"}, {Channel: "a", Avatar: "https://invalid.example"},
		{Channel: "a", Avatar: "bell", Image: "abc"}, {Channel: "a", Image: "file:///tmp/image"},
		{Channel: "a", Image: base64.StdEncoding.EncodeToString([]byte("<svg/>"))},
		{Channel: "a", Image: strings.Repeat("A", 180000)},
	} {
		if _, err := f.b.setAvatar(ownerID, "alpha", in); err == nil {
			t.Fatal("invalid avatar accepted")
		}
	}
	for i := range 17 {
		if _, err := f.b.setAvatar(ownerID, "alpha", avatarInput{Channel: fmt.Sprint(i), Avatar: "cat"}); err != nil {
			t.Fatal(err)
		}
	}
	firstPage, err := f.b.avatarPage(d.ID, 0, 0, nil)
	if err != nil || !firstPage.More || len(firstPage.Avatars) != 16 {
		t.Fatal("invalid first page")
	}
	last, err := f.b.avatarPage(d.ID, 0, firstPage.Avatars[15].Revision, nil)
	if err != nil || last.More || len(last.Avatars) != 1 {
		t.Fatal("invalid last page")
	}
}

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
