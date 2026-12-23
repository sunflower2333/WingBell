package update

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

type transport func(*http.Request) (*http.Response, error)

func (f transport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func releaseRedirect(location string) *http.Response {
	return &http.Response{
		StatusCode: http.StatusFound,
		Header:     http.Header{"Location": []string{location}},
		Body:       http.NoBody,
	}
}

func TestCurrentReleaseNeedsOnlyOneHeadRequest(t *testing.T) {
	m := New("v0.1.1", t.TempDir(), func() { t.Error("unexpected restart") })
	requests := 0
	m.client.Transport = transport(func(r *http.Request) (*http.Response, error) {
		requests++
		if r.Method != http.MethodHead || r.URL.String() != "https://github.com/sunflower2333/WingBell/releases/latest" {
			t.Fatalf("unexpected lookup: %s %s", r.Method, r.URL)
		}
		res := releaseRedirect("/" + repo + "/releases/tag/v0.1.1")
		res.Request = r
		return res, nil
	})
	for _, path := range []string{"/v1/admin/update?check=1", "/v1/admin/update"} {
		w := httptest.NewRecorder()
		m.ServeHTTP(w, httptest.NewRequest(http.MethodGet, path, nil))
		if w.Code != 200 || m.Status().State != "current" || requests != 1 {
			t.Fatalf("status %d, %s, %d requests", w.Code, w.Body, requests)
		}
	}
}

func TestRejectInvalidReleaseRedirects(t *testing.T) {
	m := New("v0.1.0", t.TempDir(), func() {})
	for _, location := range []string{
		"", "https://other.example/" + repo + "/releases/tag/v1.0.0",
		"https://github.com/someone/another/releases/tag/v1.0.0",
		releasesURL + "/tag/v1.0.0-rc.1", releasesURL + "/tag/v1.0.0?asset=1", releasesURL + "/tag/v1.0.0/other",
	} {
		m.client.Transport = transport(func(*http.Request) (*http.Response, error) {
			return releaseRedirect(location), nil
		})
		if _, err := m.latest(context.Background()); err == nil {
			t.Errorf("accepted location %q", location)
		}
	}
}

func TestRejectMissingOrAmbiguousChecksums(t *testing.T) {
	m := New("v0.1.0", t.TempDir(), func() {})
	name := "wingbell-linux-" + runtime.GOARCH + ".tar.gz"
	line := strings.Repeat("0", 64) + "  " + name + "\n"
	for _, body := range []string{"", "broken  " + name, strings.Repeat("g", 64) + "  " + name, line + line, line + strings.Repeat(" ", manifestLimit), strings.Replace(line, name, "other.tar.gz", 1)} {
		m.client.Transport = transport(func(*http.Request) (*http.Response, error) {
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body))}, nil
		})
		if _, err := m.verifiedAsset(context.Background(), "v0.1.1"); err == nil {
			t.Fatal("accepted bad checksum file")
		}
	}
}

func TestArchiveRequiresBoundedMatchingLength(t *testing.T) {
	dir := t.TempDir()
	if err := os.Chmod(dir, 0700); err != nil {
		t.Fatal(err)
	}
	m := New("v0.1.0", dir, func() {})
	blob := archive(t, "wingbell")
	a := asset{name: "wingbell-linux-" + runtime.GOARCH + ".tar.gz", digest: fmt.Sprintf("%x", sha256.Sum256(blob))}
	for _, size := range []int64{-1, 0, int64(len(blob)) - 1, int64(len(blob)) + 1, limit + 1} {
		m.client.Transport = transport(func(*http.Request) (*http.Response, error) {
			return &http.Response{StatusCode: 200, Body: io.NopCloser(bytes.NewReader(blob)), ContentLength: size}, nil
		})
		if err := m.stage("v0.1.1", a); err == nil {
			t.Fatalf("accepted invalid archive length %d", size)
		}
	}
	if _, err := os.Stat(filepath.Join(dir, "pending")); !os.IsNotExist(err) {
		t.Fatal("invalid archive was staged")
	}
}

func archive(t *testing.T, names ...string) []byte {
	t.Helper()
	var buf bytes.Buffer
	z := gzip.NewWriter(&buf)
	w := tar.NewWriter(z)
	for _, name := range names {
		if err := w.WriteHeader(&tar.Header{Name: name, Size: 3, Mode: 0755}); err != nil {
			t.Fatal(err)
		}
		w.Write([]byte("bin"))
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestInstall(t *testing.T) {
	for _, bad := range []bool{false, true} {
		dir := t.TempDir()
		if err := os.Chmod(dir, 0700); err != nil {
			t.Fatal(err)
		}
		restart := make(chan bool, 1)
		m := New("v1.9.2", dir, func() { restart <- true })
		blob := archive(t, "wingbell")
		name := "wingbell-linux-" + runtime.GOARCH + ".tar.gz"
		digest := fmt.Sprintf("%x", sha256.Sum256(blob))
		if bad {
			digest = strings.Repeat("0", 64)
		}
		m.client.Transport = transport(func(r *http.Request) (*http.Response, error) {
			var body []byte
			switch r.URL.String() {
			case latestURL:
				return releaseRedirect(releasesURL + "/tag/v1.10.0"), nil
			case releasesURL + "/download/v1.10.0/SHA256SUMS":
				body = []byte(strings.Repeat("0", 64) + "  other.tar.gz\n" + digest + "  " + name + "\n")
			case "https://github.com/" + repo + "/releases/download/v1.10.0/" + name:
				body = blob
			default:
				return nil, fmt.Errorf("unexpected URL")
			}
			return &http.Response{StatusCode: 200, Body: io.NopCloser(bytes.NewReader(body)), ContentLength: int64(len(body))}, nil
		})
		call := func(method, query string, code int) {
			w := httptest.NewRecorder()
			m.ServeHTTP(w, httptest.NewRequest(method, "/v1/admin/update?"+query, nil))
			if w.Code != code {
				t.Fatalf("got %d, %s", w.Code, w.Body)
			}
		}
		call("GET", "check=1", 200)
		if m.Status().State != "available" {
			t.Fatal(m.Status())
		}
		call("POST", "version=v1.9.3", 409)
		call("POST", "version=v1.10.0", 202)
		for i := 0; i < 200 && m.Status().State == "downloading"; i++ {
			time.Sleep(10 * time.Millisecond)
		}
		b, err := os.ReadFile(filepath.Join(dir, "pending"))
		if bad {
			if !os.IsNotExist(err) || m.Status().State != "failed" || len(restart) != 0 {
				t.Fatal("bad digest accepted")
			}
		} else {
			select {
			case <-restart:
			case <-time.After(time.Second):
				t.Fatal("no restart")
			}
			if string(b) != "bin" || m.Status().State != "restarting" {
				t.Fatal(m.Status(), err)
			}
			call("POST", "version=v1.10.0", 409)
		}
	}
}

func TestReleasePolicy(t *testing.T) {
	for _, s := range []string{"v1.0.0", "v0.9.0", "v2.0.0-rc.1", "v02.0.0", "../v2", "v3.0.0+dev", ""} {
		if newer(s, "v1.0.0") {
			t.Fatal(s)
		}
	}
	for _, names := range [][]string{{"../wingbell"}, {"wingbell", "other"}, {"dir/wingbell"}} {
		if unpack(bytes.NewReader(archive(t, names...)), t.TempDir()) == nil {
			t.Fatal(names)
		}
	}
	if allowRedirect(httptest.NewRequest("GET", "https://other.example/wingbell", nil), nil) == nil {
		t.Fatal("unsafe redirect")
	}
}
