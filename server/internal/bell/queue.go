package bell

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"log"
	"time"
)

type Result int

const (
	Uncertain Result = iota // Timeout after submission. Never fan out on an ambiguous result.
	Accepted
	Rejected
	Retry
)

type Notice struct {
	ID                    int64
	Title, Body, Priority string
	TTL                   int64
}
type Provider func(ctx context.Context, token string, notice Notice) Result
type route struct{ name, token string }

func routes(t tokenSet) []route {
	out := []route{}
	for _, r := range []route{{"xiaomi", t.Xiaomi}, {"oppo", t.Oppo}, {"vivo", t.Vivo}, {"huawei", t.Huawei}, {"honor", t.Honor}, {"fcm", t.FCM}} {
		if r.token != "" {
			out = append(out, r)
		}
	}
	return out
}

// Queued rows survive restarts. A mobile receipt in the first few seconds
// cancels the push. Only a definitive rejection permits another provider.
func (b *Bell) dispatch(ctx context.Context) (bool, error) {
	var id, expires int64
	var tries int
	var device, spec, tokens string
	var private bool
	stamp := now()
	err := b.db.QueryRowContext(ctx, `SELECT m.id,d.device,m.spec,m.expires,d.tries,v.tokens,v.private FROM deliveries d
 JOIN messages m ON m.id=d.msg JOIN devices v ON v.id=d.device
 WHERE d.state='queued' AND d.due<=? AND m.expires>? ORDER BY d.due,m.id LIMIT 1`, stamp, stamp).Scan(&id, &device, &spec, &expires, &tries, &tokens, &private)
	if errors.Is(err, sql.ErrNoRows) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	var s Send
	var t tokenSet
	if err = json.Unmarshal([]byte(spec), &s); err != nil {
		return false, err
	}
	if err = json.Unmarshal([]byte(tokens), &t); err != nil {
		return false, err
	}
	n := Notice{id, s.Title, s.Body, s.Priority, expires - stamp}
	if private {
		n.Title = "羽铃"
		n.Body = "收到一条新消息"
	}
	state, path := "sync_only", ""
	due := stamp
	for _, r := range routes(t) {
		p := b.providers[r.name]
		if p == nil {
			continue
		}
		var active int
		if err = b.db.QueryRow(`SELECT COUNT(*) FROM deliveries d JOIN devices v ON d.device=v.id
 WHERE d.msg=? AND d.device=? AND d.state='queued' AND v.tokens=? AND v.private=?`, id, device, tokens, private).Scan(&active); err != nil {
			return false, err
		}
		if active == 0 {
			return true, nil
		}
		path = r.name
		c, cancel := context.WithTimeout(ctx, 15*time.Second)
		result := p(c, r.token, n)
		cancel()
		switch result {
		case Accepted:
			state = "accepted"
		case Rejected:
			state = "rejected"
			continue
		case Retry:
			if tries < 5 {
				state = "queued"
				due += int64(10 << tries)
			} else {
				state = "failed"
			}
		default:
			state = "unknown"
		}
		break
	}
	_, err = b.db.Exec("UPDATE deliveries SET state=?,route=?,tries=tries+1,due=? WHERE msg=? AND device=? AND state='queued'", state, path, due, id, device)
	return true, err
}

func (b *Bell) Run(ctx context.Context) {
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	var last int64
	for {
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
		}
		if now()-last > 300 {
			last = now()
			if _, e := b.db.Exec("DELETE FROM grants WHERE expires<=?", last); e != nil {
				log.Print("pairing cleanup failed")
			}
			// Release the single SQLite connection between batches after downtime.
			for ctx.Err() == nil {
				res, e := b.db.ExecContext(ctx, "DELETE FROM messages WHERE id IN (SELECT id FROM messages WHERE expires<=? ORDER BY expires LIMIT 256)", last)
				if e != nil {
					log.Print("inbox cleanup failed")
					break
				}
				if n, err := res.RowsAffected(); err != nil || n < 256 {
					break
				}
			}
		}
		for i := 0; i < 64 && ctx.Err() == nil; i++ {
			more, e := b.dispatch(ctx)
			if e != nil {
				log.Print("queue read or update failed")
				break
			}
			if !more {
				break
			}
		}
	}
}
