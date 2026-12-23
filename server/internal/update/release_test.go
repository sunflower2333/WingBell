package update

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/json"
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

func TestGitHubReleaseAuthentication(t *testing.T) {
	for _, tc := range []struct {
		name, token, auth string
	}{
		{"anonymous", "", ""},
		{"blank", " \t", ""},
		{"authenticated", " test-only-token\n", "Bearer test-only-token"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("GH_TOKEN", tc.token)
			m := New("v0.1.1", t.TempDir(), func() {})
			calls := 0
			m.client.Transport = transport(func(r *http.Request) (*http.Response, error) {
				calls++
				if r.Method != http.MethodGet || r.URL.String() != "https://api.github.com/repos/sunflower2333/WingBell/releases/latest" {
					t.Fatal("unexpected release endpoint")
				}
				if r.Header.Get("Authorization") != tc.auth || r.Header.Get("Accept") != "application/vnd.github+json" {
					t.Fatal("unexpected release request headers")
				}
				return &http.Response{StatusCode: http.StatusUnauthorized, Body: http.NoBody}, nil
			})
			w := httptest.NewRecorder()
			m.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/v1/admin/update?check=1", nil))
			if calls != 1 || w.Code != http.StatusBadGateway || strings.Contains(w.Body.String(), "test-only-token") {
				t.Fatal("failed API request was retried or exposed credentials")
			}
		})
	}
}

func TestAuthenticatedMetadataCannotRedirect(t *testing.T) {
	t.Setenv("GH_TOKEN", "test-only-token")
	m := New("v0.1.1", t.TempDir(), func() {})
	calls := 0
	m.client.Transport = transport(func(r *http.Request) (*http.Response, error) {
		calls++
		return &http.Response{StatusCode: http.StatusFound, Body: http.NoBody,
			Header: http.Header{"Location": {"https://github.com/" + repo + "/releases/latest"}}}, nil
	})
	if _, _, err := m.latest(context.Background()); err == nil || calls != 1 {
		t.Fatal("release API redirect was accepted")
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
	t.Setenv("GH_TOKEN", "test-only-token")
	for _, bad := range []bool{false, true} {
		dir := t.TempDir()
		if err := os.Chmod(dir, 0700); err != nil {
			t.Fatal(err)
		}
		restart := make(chan bool, 1)
		m := New("v1.9.2", dir, func() { restart <- true })
		blob := archive(t, "wingbell")
		name := "wingbell-linux-" + runtime.GOARCH + ".tar.gz"
		digest := fmt.Sprintf("sha256:%x", sha256.Sum256(blob))
		if bad {
			digest = "sha256:" + strings.Repeat("0", 64)
		}
		meta, _ := json.Marshal(release{Tag: "v1.10.0", Assets: []asset{{name, digest, int64(len(blob))}}})
		m.client.Transport = transport(func(r *http.Request) (*http.Response, error) {
			var body []byte
			if r.URL.String() != latestURL && r.Header.Get("Authorization") != "" {
				t.Error("credential sent to asset server")
			}
			switch r.URL.String() {
			case latestURL:
				if r.Header.Get("Authorization") != "Bearer test-only-token" {
					t.Error("missing GitHub token on release lookup")
				}
				body = meta
			case "https://github.com/" + repo + "/releases/download/v1.10.0/" + name:
				return &http.Response{StatusCode: http.StatusFound, Body: http.NoBody,
					Header: http.Header{"Location": {"https://release-assets.githubusercontent.com/archive"}}}, nil
			case "https://release-assets.githubusercontent.com/archive":
				body = blob
			default:
				return nil, fmt.Errorf("unexpected URL")
			}
			return &http.Response{StatusCode: 200, Body: io.NopCloser(bytes.NewReader(body))}, nil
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
