package bell

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/jpeg"
	"image/png"
	"strings"
	"testing"
)

func TestImageMCPRoundTrip(t *testing.T) {
	f := setup(t)
	d := f.ownerPhone()
	var data bytes.Buffer
	img := image.NewGray(image.Rect(0, 0, 320, 220))
	if err := (&png.Encoder{CompressionLevel: png.NoCompression}).Encode(&data, img); err != nil {
		t.Fatal(err)
	}
	enc := base64.StdEncoding.EncodeToString(data.Bytes())
	if len(enc) < 65536 {
		t.Fatal("fixture must exceed the old request cap")
	}
	msg := Send{Title: "Chart", Body: "Report\n\n![chart](data:image/png;base64," + enc + ")", Nonce: "report"}
	input, _ := json.Marshal(msg)
	payload := `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"send_message","arguments":` + string(input) + `}}`
	r := f.call("POST", "/mcp", first, payload, 200)
	if !strings.Contains(r, `"duplicate":false`) || strings.Contains(r, enc) {
		t.Fatal("invalid inline receipt")
	}
	if !strings.Contains(f.call("POST", "/mcp", first, payload, 200), `"duplicate":true`) {
		t.Fatal("retry was not recognized")
	}
	data.Reset()
	if err := jpeg.Encode(&data, img, nil); err != nil {
		t.Fatal(err)
	}
	j := base64.StdEncoding.EncodeToString(data.Bytes())
	input, _ = json.Marshal(Send{Title: "Photo", Body: "JPEG", Image: j})
	f.call("POST", "/v1/messages", first, string(input), 202)
	var messages []Message
	body := f.call("GET", "/v1/messages?after=0", d.Token, "", 200)
	if json.Unmarshal([]byte(body), &messages) != nil || len(messages) != 2 ||
		messages[0].Image != enc || messages[0].Body != "Report\n\n![chart](cid:image)" ||
		messages[1].Image != j || messages[1].Body != "JPEG" {
		t.Fatal("image or message changed in transit")
	}
}

func TestInvalidImages(t *testing.T) {
	sample := func(w, h int) string {
		var buf bytes.Buffer
		if err := png.Encode(&buf, image.NewGray(image.Rect(0, 0, w, h))); err != nil {
			t.Fatal(err)
		}
		return base64.StdEncoding.EncodeToString(buf.Bytes())
	}
	valid := sample(32, 32)
	inline := "![chart](data:image/png;base64," + valid + ")"
	for i, v := range []Send{
		{Image: "invalid base64"}, {Image: "https://invalid.example/a.png"},
		{Image: base64.StdEncoding.EncodeToString([]byte("<svg/>"))},
		{Image: valid[:len(valid)-12]}, {Image: sample(2049, 1)}, {Image: sample(1700, 1700)},
		{Image: strings.Repeat("A", base64.StdEncoding.EncodedLen(maxImageBytes)+4)},
		{Image: valid, Body: inline}, {Body: inline + inline}, {Body: strings.Replace(inline, "png", "jpeg", 1)},
		{Body: "![x](data:image/svg+xml;base64,AAAA)"},
	} {
		if v.normalizeImage() == nil {
			t.Errorf("accepted invalid case %d", i)
		}
	}
}
