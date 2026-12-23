// Package update installs stable WingBell releases from the official repository.
package update

import (
	"archive/tar"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"time"
)

// Version is replaced by the release workflow. Keep the source build in sync.
var Version = "v0.1.3"

func newer(tag, current string) bool {
	if !stable.MatchString(tag) || !stable.MatchString(current) {
		return false
	}
	a, b := strings.Split(tag[1:], "."), strings.Split(current[1:], ".")
	for i := range a {
		if len(a[i]) != len(b[i]) {
			return len(a[i]) > len(b[i])
		}
		if a[i] != b[i] {
			return a[i] > b[i]
		}
	}
	return false
}

const RestartCode = 75
const repo = "sunflower2333/WingBell"
const latestURL = "https://api.github.com/repos/" + repo + "/releases/latest"
const limit = 64 << 20

var stable = regexp.MustCompile("^v(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)$")
var noRelease = errors.New("no stable release")

type Status struct {
	Current string `json:"current"`
	Latest  string `json:"latest,omitempty"`
	State   string `json:"state"`
	Arch    string `json:"arch"`
}
type Manager struct {
	mu      sync.Mutex
	status  Status
	dir     string
	restart func()
	client  *http.Client
}

func New(version, dir string, restart func()) *Manager {
	state := "idle"
	if restart == nil {
		state = "unsupported"
	} else if os.Getenv("WINGBELL_ROLLED_BACK") == "1" {
		state = "rolled_back"
	}
	return &Manager{status: Status{Current: version, State: state, Arch: runtime.GOARCH}, dir: dir, restart: restart,
		client: &http.Client{Timeout: 2 * time.Minute, CheckRedirect: allowRedirect}}
}

func allowRedirect(req *http.Request, via []*http.Request) error {
	// Only public asset downloads may follow redirects. Keep API credentials
	// confined to the exact release metadata endpoint.
	if len(via) > 0 && via[0].URL.String() == latestURL {
		return http.ErrUseLastResponse
	}
	u := req.URL
	if len(via) > 3 || u.Scheme != "https" || u.User != nil || u.Port() != "" || (u.Host != "release-assets.githubusercontent.com" && u.Host != "objects.githubusercontent.com" && u.Host != "github.com") {
		return errors.New("unexpected asset redirect")
	}
	return nil
}

func (m *Manager) get(ctx context.Context, address string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, "GET", address, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "WingBell-updater")
	if address == latestURL {
		req.Header.Set("Accept", "application/vnd.github+json")
		if token := strings.TrimSpace(os.Getenv("GH_TOKEN")); token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
	}
	res, err := m.client.Do(req)
	if err != nil {
		return nil, err
	}
	if res.StatusCode != 200 {
		res.Body.Close()
		if address == latestURL && res.StatusCode == 404 {
			return nil, noRelease
		}
		return nil, fmt.Errorf("release HTTP %d", res.StatusCode)
	}
	return res, nil
}

type asset struct {
	Name   string `json:"name"`
	Digest string `json:"digest"`
	Size   int64  `json:"size"`
}
type release struct {
	Tag        string  `json:"tag_name"`
	Draft      bool    `json:"draft"`
	Prerelease bool    `json:"prerelease"`
	Assets     []asset `json:"assets"`
}

func (m *Manager) latest(ctx context.Context) (string, asset, error) {
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	res, err := m.get(ctx, latestURL)
	if err != nil {
		return "", asset{}, err
	}
	defer res.Body.Close()
	var r release
	if err = json.NewDecoder(io.LimitReader(res.Body, 2<<20)).Decode(&r); err != nil || r.Draft || r.Prerelease || !stable.MatchString(r.Tag) {
		return "", asset{}, errors.New("invalid release")
	}
	name := "wingbell-linux-" + runtime.GOARCH + ".tar.gz"
	for _, a := range r.Assets {
		if a.Name != name {
			continue
		}
		sum, err := hex.DecodeString(strings.TrimPrefix(a.Digest, "sha256:"))
		if err != nil || len(sum) != sha256.Size || !strings.HasPrefix(a.Digest, "sha256:") || a.Size <= 0 || a.Size > limit {
			break
		}
		return r.Tag, a, nil
	}
	return "", asset{}, errors.New("missing verified release asset")
}

func (m *Manager) stage(tag string, a asset) error {
	if err := os.MkdirAll(m.dir, 0700); err != nil {
		return err
	}
	if err := checkDir(m.dir); err != nil {
		return err
	}
	address := "https://github.com/" + repo + "/releases/download/" + url.PathEscape(tag) + "/" + a.Name
	res, err := m.get(context.Background(), address)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	f, err := os.CreateTemp(m.dir, "archive-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	defer f.Close()
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(f, h), io.LimitReader(res.Body, a.Size+1))
	if err != nil || n != a.Size || "sha256:"+hex.EncodeToString(h.Sum(nil)) != a.Digest {
		return errors.New("release verification failed")
	}
	if _, err = f.Seek(0, 0); err != nil {
		return err
	}
	return unpack(f, m.dir)
}

func unpack(r io.Reader, dir string) error {
	z, err := gzip.NewReader(r)
	if err != nil {
		return err
	}
	defer z.Close()
	tr := tar.NewReader(io.LimitReader(z, limit+4096))
	h, err := tr.Next()
	if err != nil || h.Name != "wingbell" || h.Typeflag != tar.TypeReg || h.Size <= 0 || h.Size > limit {
		return errors.New("invalid release archive")
	}
	f, err := os.CreateTemp(dir, "binary-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = io.Copy(f, tr)
	if err == nil {
		err = f.Chmod(0700)
	}
	if err == nil {
		err = f.Sync()
	}
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	if _, err = tr.Next(); err != io.EOF {
		return errors.New("unexpected archive member")
	}
	return os.Rename(f.Name(), filepath.Join(dir, "pending"))
}

func (m *Manager) finish(state, tag string) Status {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.status.State = state
	m.status.Latest = tag
	return m.status
}

func (m *Manager) Status() Status {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.status
}

// ServeHTTP is mounted behind the administrator device middleware only.
func (m *Manager) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	respond := func(code int, s Status) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(code)
		_ = json.NewEncoder(w).Encode(s)
	}
	install := r.Method == "POST"
	m.mu.Lock()
	s := m.status
	if s.State == "unsupported" || (!install && r.URL.Query().Get("check") != "1") ||
		s.State == "checking" || s.State == "downloading" || s.State == "restarting" {
		m.mu.Unlock()
		if install {
			respond(409, s)
		} else {
			respond(200, s)
		}
		return
	}
	m.status.State = "checking"
	m.mu.Unlock()
	tag, a, err := m.latest(r.Context())
	if errors.Is(err, noRelease) {
		respond(200, m.finish("no_release", ""))
		return
	}
	if err != nil {
		respond(502, m.finish("failed", ""))
		return
	}
	if !newer(tag, s.Current) {
		respond(200, m.finish("current", tag))
		return
	}
	if !install {
		respond(200, m.finish("available", tag))
		return
	}
	// Require the exact version the administrator saw. Never accept a URL.
	if r.URL.Query().Get("version") != tag {
		respond(409, m.finish("available", tag))
		return
	}
	respond(202, m.finish("downloading", tag))
	go func() {
		if err := m.stage(tag, a); err != nil {
			m.finish("failed", tag)
			return
		}
		m.finish("restarting", tag)
		m.restart()
	}()
}
