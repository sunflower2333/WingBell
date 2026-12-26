package bell

import (
	"database/sql"
	"errors"

	"golang.org/x/time/rate"
)

// Bounds on what one user can hold on a shared server. They sit far above
// ordinary use and never remove existing data.
const (
	maxKeys     = 100
	maxGroups   = 100
	maxAvatars  = 1000
	maxLive     = 16 // Per device.
	maxMessages = 10000
	maxStored   = 256 << 20
)

var errFull = errors.New("inbox storage limit reached, wait for older messages to expire")

// Call inside the transaction that added the message, before committing it.
func checkStorage(tx *sql.Tx, user string) error {
	var count, size int64
	if err := tx.QueryRow("SELECT count(*),coalesce(sum(size),0) FROM messages WHERE user_id=?", user).Scan(&count, &size); err != nil {
		return err
	}
	if count > maxMessages || size > maxStored {
		return errFull
	}
	return nil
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
