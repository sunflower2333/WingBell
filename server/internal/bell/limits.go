package bell

import (
	"database/sql"
	"errors"
	"strconv"

	"golang.org/x/time/rate"
)

// Bounds on what one user can hold on a shared server.
const (
	maxKeys     = 100
	maxGroups   = 100
	maxAvatars  = 1000
	maxLive     = 16 // Per device.
	maxMessages = 10000
	maxStored   = 256 << 20
)

var errFull = errors.New("inbox storage limit reached, wait for older messages to expire")

type storagePolicy struct {
	ttl, messages, bytes int64
	dropOldest           bool
}

func defaultStorage() storagePolicy {
	return storagePolicy{ttl: 7 * 86400, messages: maxMessages, bytes: maxStored}
}

// ConfigureStorage runs once before serving. Existing expiry times stay intact.
func (b *Bell) ConfigureStorage(days, overflow string) error {
	p := defaultStorage()
	if days != "" {
		n, err := strconv.Atoi(days)
		if err != nil || n < 1 || n > 30 {
			return errors.New("WINGBELL_RETENTION_DAYS must be an integer from 1 to 30")
		}
		p.ttl = int64(n) * 86400
	}
	switch overflow {
	case "", "reject":
	case "drop_oldest":
		p.dropOldest = true
	default:
		return errors.New("WINGBELL_OVERFLOW_POLICY must be reject or drop_oldest")
	}
	b.storage = p
	return nil
}

// The insert, any eviction and all delivery records commit or roll back together.
func (p storagePolicy) check(tx *sql.Tx, user string, inserted, stamp int64) error {
	var count, size int64
	measure := func() error {
		return tx.QueryRow("SELECT count(*),coalesce(sum(size),0) FROM messages WHERE user_id=?", user).Scan(&count, &size)
	}
	fits := func() bool { return count <= p.messages && size <= p.bytes }
	if err := measure(); err != nil || fits() {
		return err
	}
	// The periodic sweep may not have run yet. Reclaim expired rows first.
	if _, err := tx.Exec("DELETE FROM messages WHERE user_id=? AND expires<=? AND id<?", user, stamp, inserted); err != nil {
		return err
	}
	if err := measure(); err != nil || fits() {
		return err
	}
	if !p.dropOldest {
		return errFull
	}
	// AUTOINCREMENT gives a stable arrival order even if the wall clock moves.
	rows, err := tx.Query("SELECT id,size FROM messages WHERE user_id=? AND id<? ORDER BY id", user, inserted)
	if err != nil {
		return err
	}
	defer rows.Close()
	var cutoff, bytes int64
	for !fits() && rows.Next() {
		if err = rows.Scan(&cutoff, &bytes); err != nil {
			return err
		}
		count--
		size -= bytes
	}
	if err = rows.Err(); err != nil {
		return err
	}
	if err = rows.Close(); err != nil {
		return err
	}
	if !fits() {
		return errFull
	}
	_, err = tx.Exec("DELETE FROM messages WHERE user_id=? AND id<=?", user, cutoff)
	return err
}

// Limit each device separately, so a faulty or stolen phone cannot stop the
// user's other devices from revoking it.
func (b *Bell) allowPhone(id string) bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	l := b.phones[id]
	if l == nil {
		l = rate.NewLimiter(20, 200)
		b.phones[id] = l
	}
	return l.Allow()
}
