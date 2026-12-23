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
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"time"
)

// Version is replaced by the release workflow. Keep the source build in sync.
var Version = "v0.1.1"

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
const releasesURL = "https://github.com/" + repo + "/releases"
const latestURL = releasesURL + "/latest"
const manifestLimit = 64 << 10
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
	u := req.URL
	if len(via) > 3 || u.Scheme != "https" || u.User != nil || u.Port() != "" || (u.Host != "release-assets.githubusercontent.com" && u.Host != "objects.githubusercontent.com" && u.Host != "github.com") {
		return errors.New("unexpected asset redirect")
	}
	return nil
}

// Read the release tag from GitHub's first redirect, without using the
// IP-limited REST API or following a redirect to an unrelated page.
func (m *Manager) latest(ctx context.Context) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodHead, latestURL, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("User-Agent", "WingBell-updater")
	client := *m.client
	client.CheckRedirect = func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	}
	res, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer res.Body.Close()
	switch res.StatusCode {
	case http.StatusNotFound:
		return "", noRelease
	case http.StatusMovedPermanently, http.StatusFound, http.StatusSeeOther, http.StatusTemporaryRedirect, http.StatusPermanentRedirect:
	default:
		return "", fmt.Errorf("release lookup HTTP %d", res.StatusCode)
	}
	location, err := res.Location()
	if err != nil {
		return "", err
	}
	if location.String() == releasesURL {
		return "", noRelease
	}
	tag, ok := strings.CutPrefix(location.String(), releasesURL+"/tag/")
	if !ok || !stable.MatchString(tag) {
		return "", errors.New("invalid release redirect")
	}
	return tag, nil
}

func (m *Manager) download(ctx context.Context, tag, name string) (*http.Response, error) {
	address := releasesURL + "/download/" + tag + "/" + name
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "WingBell-updater")
	res, err := m.client.Do(req)
	if err != nil {
		return nil, err
	}
	if res.StatusCode != 200 {
		res.Body.Close()
		return nil, fmt.Errorf("release HTTP %d", res.StatusCode)
	}
	return res, nil
}

type asset struct {
	name   string
	digest string
}

// Pin both downloads to the tag the administrator sees. A newer release
// appearing between requests must not change the selected archive.
func (m *Manager) verifiedAsset(ctx context.Context, tag string) (asset, error) {
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	res, err := m.download(ctx, tag, "SHA256SUMS")
	if err != nil {
		return asset{}, err
	}
	defer res.Body.Close()
	body, err := io.ReadAll(io.LimitReader(res.Body, manifestLimit+1))
	if err != nil || len(body) > manifestLimit {
		return asset{}, errors.New("invalid release checksum file")
	}
	a := asset{name: "wingbell-linux-" + runtime.GOARCH + ".tar.gz"}
	for _, line := range strings.Split(string(body), "\n") {
		fields := strings.Fields(line)
		if len(fields) != 2 || fields[1] != a.name {
			continue
		}
		sum, err := hex.DecodeString(fields[0])
		if err != nil || len(sum) != sha256.Size || a.digest != "" {
			return asset{}, errors.New("invalid or duplicate release checksum")
		}
		a.digest = hex.EncodeToString(sum)
	}
	if a.digest == "" {
		return asset{}, errors.New("missing release checksum")
	}
	return a, nil
}

func (m *Manager) stage(tag string, a asset) error {
	if err := os.MkdirAll(m.dir, 0700); err != nil {
		return err
	}
	if err := checkDir(m.dir); err != nil {
		return err
	}
	res, err := m.download(context.Background(), tag, a.name)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if res.ContentLength <= 0 || res.ContentLength > limit {
		return errors.New("invalid release archive size")
	}
	f, err := os.CreateTemp(m.dir, "archive-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	defer f.Close()
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(f, h), io.LimitReader(res.Body, res.ContentLength+1))
	if err != nil || n != res.ContentLength || hex.EncodeToString(h.Sum(nil)) != a.digest {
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
	tag, err := m.latest(r.Context())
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
	// Require the exact version the administrator saw. Never accept a URL.
	if install && r.URL.Query().Get("version") != tag {
		respond(409, m.finish("available", tag))
		return
	}
	a, err := m.verifiedAsset(r.Context(), tag)
	if err != nil {
		respond(502, m.finish("failed", ""))
		return
	}
	if !install {
		respond(200, m.finish("available", tag))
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
