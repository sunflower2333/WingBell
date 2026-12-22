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
	"strings"
	"syscall"
	"time"

	"github.com/skip2/go-qrcode"
	"github.com/sunflower2333/WingBell/server/internal/bell"
)

func main() {
	log.SetFlags(log.Ldate | log.Ltime | log.LUTC)
	if e := run(os.Args[1:]); e != nil {
		log.Fatal(e)
	}
}

func run(args []string) error {
	const usage = "wingbell [serve | pair https://host | revoke DEVICE_ID | devices]\nSet WINGBELL_DB and WINGBELL_API_KEY. Terminate HTTPS at a reverse proxy."
	cmd := "serve"
	if len(args) > 0 {
		cmd = args[0]
	}
	if cmd == "--help" || cmd == "help" {
		fmt.Println(usage)
		return nil
	}
	path := os.Getenv("WINGBELL_DB")
	if path == "" {
		path = "wingbell.db"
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
		if len(args) != 2 {
			return errors.New(usage)
		}
		u, e := url.Parse(args[1])
		if e != nil || u.Hostname() == "" || u.User != nil || u.Scheme != "https" || u.RawQuery != "" || u.Fragment != "" || strings.Trim(u.Path, "/") != "" {
			return errors.New("expected an HTTPS origin")
		}
		code, e := bell.Grant(db)
		if e != nil {
			return e
		}
		raw, _ := json.Marshal(map[string]string{"url": args[1], "code": code})
		qr, e := qrcode.New(string(raw), qrcode.Medium)
		if e != nil {
			return e
		}
		fmt.Printf("%s\nServer: %s\nSingle-use pairing code (10 minutes): %s\n", qr.ToSmallString(false), args[1], code)
		return nil
	case "revoke":
		if len(args) != 2 {
			return errors.New(usage)
		}
		return bell.Revoke(db, args[1])
	case "devices":
		rows, err := db.Query("SELECT id,platform,name FROM devices")
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var id, p, name string
			if err = rows.Scan(&id, &p, &name); err != nil {
				return err
			}
			fmt.Printf("%s  %s  %q\n", id, p, name)
		}
		return rows.Err()
	case "serve":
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
	b, e := bell.New(db, agents, providers)
	if e != nil {
		return e
	}
	addr := os.Getenv("WINGBELL_LISTEN")
	if addr == "" {
		addr = "127.0.0.1:8787"
	}
	host, _, e := net.SplitHostPort(addr)
	if e != nil || !net.ParseIP(host).IsLoopback() {
		return errors.New("bind to a loopback IP behind an HTTPS reverse proxy")
	}
	srv := http.Server{Addr: addr, Handler: b.Handler(), ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 15 * time.Second, IdleTimeout: 75 * time.Second, MaxHeaderBytes: 16384}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	done := make(chan struct{})
	go func() { defer close(done); b.Run(ctx) }()
	go func() {
		<-ctx.Done()
		c, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		_ = srv.Shutdown(c)
	}()
	log.Printf("Listening on %s with %d push providers", addr, len(providers))
	e = srv.ListenAndServe()
	stop()
	<-done
	if errors.Is(e, http.ErrServerClosed) {
		return nil
	}
	return e
}
