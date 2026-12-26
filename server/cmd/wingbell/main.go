package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/skip2/go-qrcode"
	"github.com/sunflower2333/WingBell/server/internal/bell"
	"github.com/sunflower2333/WingBell/server/internal/update"
)

var restart = errors.New("restart after update")

func main() {
	log.SetFlags(log.Ldate | log.Ltime | log.LUTC)
	if e := run(os.Args[1:]); e != nil {
		if errors.Is(e, restart) {
			os.Exit(update.RestartCode)
		}
		log.Fatal(e)
	}
}

// A trailing slash keeps relative requests below the proxy prefix.
var basePath = regexp.MustCompile(`^/([A-Za-z0-9_-]+/)*$`)

func checkBaseURL(raw string) error {
	u, e := url.Parse(raw)
	if e != nil || u.Hostname() == "" || u.User != nil || u.Scheme != "https" ||
		len(raw) > 512 || strings.ContainsAny(raw, "?#") ||
		(u.Path != "" && !basePath.MatchString(u.EscapedPath())) {
		return errors.New("expected an HTTPS base URL with a trailing slash on any path")
	}
	return nil
}

func printCode(baseURL, code string) error {
	raw, _ := json.Marshal(map[string]string{"url": baseURL, "code": code})
	qr, e := qrcode.New(string(raw), qrcode.Medium)
	if e != nil {
		return e
	}
	fmt.Printf("%s\nServer: %s\nSingle-use pairing code (10 minutes): %s\n", qr.ToSmallString(false), baseURL, code)
	return nil
}

func run(args []string) error {
	const usage = "wingbell [serve | version | pair https://host [--admin] | revoke DEVICE_ID | devices]\nSet WINGBELL_ADMIN_TOKEN for in-app key management. Terminate HTTPS for the API at a reverse proxy."
	cmd := "serve"
	if len(args) > 0 {
		cmd = args[0]
	}
	if cmd == "--help" || cmd == "help" {
		fmt.Println(usage)
		return nil
	}
	if cmd == "version" {
		fmt.Println(update.Version)
		return nil
	}
	path := os.Getenv("WINGBELL_DB")
	if path == "" {
		path = "wingbell.db"
	}
	dir := os.Getenv("WINGBELL_UPDATE_DIR")
	if dir == "" {
		dir = filepath.Join(filepath.Dir(path), ".wingbell-updates")
	}
	dir, e := filepath.Abs(dir)
	if e != nil {
		return e
	}
	if cmd == "serve" && runtime.GOOS == "linux" && (runtime.GOARCH == "amd64" || runtime.GOARCH == "arm64") && os.Getenv("WINGBELL_DISABLE_UPDATES") != "1" {
		return update.Supervise(dir)
	}
	f, e := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0600)
	if e != nil {
		return e
	}
	f.Close()
	db, e := bell.Open(path)
	if e != nil {
		return e
	}
	defer db.Close()
	switch cmd {
	case "pair":
		if len(args) != 2 && !(len(args) == 3 && args[2] == "--admin") {
			return errors.New(usage)
		}
		if e := checkBaseURL(args[1]); e != nil {
			return e
		}
		var code string
		if len(args) == 3 {
			code, e = bell.AdminGrant(db, os.Getenv("WINGBELL_ADMIN_TOKEN"))
		} else {
			code, e = bell.Grant(db)
		}
		if e != nil {
			return e
		}
		return printCode(args[1], code)
	case "revoke":
		if len(args) != 2 {
			return errors.New(usage)
		}
		return bell.Revoke(db, args[1])
	case "devices":
		rows, err := db.Query("SELECT id,created_at FROM devices ORDER BY created_at DESC")
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var id string
			var created int64
			if err = rows.Scan(&id, &created); err != nil {
				return err
			}
			when := "unknown"
			if created > 0 {
				when = time.Unix(created, 0).UTC().Format(time.RFC3339)
			}
			fmt.Printf("%s  %s\n", id, when)
		}
		return rows.Err()
	case "serve", "serve-worker":
	default:
		return errors.New(usage)
	}
	agents := map[string]string{}
	if entries := os.Getenv("WINGBELL_AGENTS"); entries != "" {
		if json.Unmarshal([]byte(entries), &agents) != nil || agents == nil {
			return errors.New("expected WINGBELL_AGENTS JSON mapping names to keys")
		}
	}
	if key := os.Getenv("WINGBELL_API_KEY"); key != "" {
		agents["default"] = key
	}
	providers, e := bell.Providers()
	if e != nil {
		return e
	}
	b, e := bell.NewWithAdmin(db, agents, providers, os.Getenv("WINGBELL_ADMIN_TOKEN"))
	if e != nil {
		return e
	}
	if e = b.ConfigureStorage(os.Getenv("WINGBELL_RETENTION_DAYS"), os.Getenv("WINGBELL_OVERFLOW_POLICY")); e != nil {
		return e
	}
	addr := os.Getenv("WINGBELL_LISTEN")
	if addr == "" {
		addr = "127.0.0.1:8787"
	}
	host, _, e := net.SplitHostPort(addr)
	if e != nil || (!net.ParseIP(host).IsLoopback() && !(host == "0.0.0.0" && os.Getenv("WINGBELL_CONTAINER") == "1")) {
		return errors.New("bind to a loopback IP behind an HTTPS reverse proxy")
	}
	b.PublicURL = os.Getenv("WINGBELL_PUBLIC_URL")
	if b.PublicURL != "" {
		if e := checkBaseURL(b.PublicURL); e != nil {
			return e
		}
	}
	ln, e := net.Listen("tcp", addr)
	if e != nil {
		return e
	}
	defer ln.Close()
	if b.PublicURL != "" {
		code, e := b.BootstrapCode()
		if e != nil {
			return e
		}
		if code != "" {
			fmt.Println("Administrator pairing. Keep this code private.")
			if e := printCode(b.PublicURL, code); e != nil {
				return e
			}
		}
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	var restarting atomic.Bool
	var requestRestart func()
	if cmd == "serve-worker" {
		requestRestart = func() { restarting.Store(true); stop() }
	}
	b.Updates = update.New(update.Version, dir, requestRestart)
	srv := http.Server{Addr: addr, Handler: b.Handler(), ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 15 * time.Second, IdleTimeout: 75 * time.Second, MaxHeaderBytes: 16384}
	if cmd == "serve-worker" {
		if e := update.Ready(); e != nil {
			return e
		}
	}
	done := make(chan struct{})
	drained := make(chan struct{})
	go func() { defer close(done); b.Run(ctx) }()
	go func() {
		<-ctx.Done()
		shutdown, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		_ = srv.Shutdown(shutdown)
		close(drained)
	}()
	log.Printf("Listening on %s with %d push providers", addr, len(providers))
	if os.Getenv("WINGBELL_ADMIN_TOKEN") == "" {
		log.Print("Administrator pairing disabled. Set WINGBELL_ADMIN_TOKEN to enable it.")
	}
	e = srv.Serve(ln)
	stop()
	<-done
	<-drained
	if restarting.Load() {
		return restart
	}
	if errors.Is(e, http.ErrServerClosed) {
		return nil
	}
	return e
}
