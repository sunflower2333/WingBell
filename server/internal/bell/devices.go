package bell

import (
	"database/sql"
	"net/http"
)

// Keep old registrations usable. A zero timestamp means the pairing predates
// this migration. Removing a device also cancels its unused replacement code.
func migrateDevices(db *sql.DB) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for _, migration := range []struct{ table, column, statement string }{
		{"devices", "created_at", "ALTER TABLE devices ADD COLUMN created_at INTEGER NOT NULL DEFAULT 0"},
		{"grants", "replaces_device", "ALTER TABLE grants ADD COLUMN replaces_device TEXT REFERENCES devices(id) ON DELETE CASCADE"},
		{"messages", "confirmed", "ALTER TABLE messages ADD COLUMN confirmed TEXT"},
	} {
		var exists bool
		if err := tx.QueryRow("SELECT EXISTS(SELECT 1 FROM pragma_table_info(?) WHERE name=?)",
			migration.table, migration.column).Scan(&exists); err != nil {
			return err
		}
		if !exists {
			if _, err := tx.Exec(migration.statement); err != nil {
				return err
			}
		}
	}
	// Cascading deletion removes the delivery rows. Keep the highest confirmed
	// state on the message, without retaining the former pairing's identity.
	if _, err = tx.Exec(`CREATE TRIGGER IF NOT EXISTS retain_inbox_receipt
 BEFORE DELETE ON devices BEGIN
 UPDATE messages SET confirmed=d.state FROM deliveries d
 WHERE d.device=OLD.id AND d.msg=messages.id AND d.state IN ('received','read')
 AND (confirmed IS NULL OR (confirmed='received' AND d.state='read'));
 END`); err != nil {
		return err
	}
	return tx.Commit()
}

// Call only after the database operation commits. The socket registry and
// the live handshake both use this lock to avoid reviving a revoked session.
func (b *Bell) disconnect(device string) {
	b.mu.Lock()
	defer b.mu.Unlock()
	for ch, s := range b.sockets {
		if s.device == device {
			close(ch)
			delete(b.sockets, ch)
		}
	}
}

func (b *Bell) myDevices(w http.ResponseWriter, r *http.Request, current string) {
	if r.PathValue("device") == current {
		fail(w, 409, "use the local unpair action for this device")
		return
	}
	var user string
	if err := b.db.QueryRowContext(r.Context(), "SELECT user_id FROM devices WHERE id=?", current).Scan(&user); err != nil {
		fail(w, 401, "unpaired device")
		return
	}
	b.manageDevices(w, r, user)
}

func (b *Bell) userDevices(w http.ResponseWriter, r *http.Request) {
	user := r.PathValue("user")
	var exists bool
	if err := b.db.QueryRowContext(r.Context(), "SELECT EXISTS(SELECT 1 FROM users WHERE id=? AND id<>?)", user, ownerID).Scan(&exists); err != nil {
		fail(w, 500, "cannot read user")
		return
	}
	if !exists {
		fail(w, 404, "unknown user")
		return
	}
	b.manageDevices(w, r, user)
}

func (b *Bell) manageDevices(w http.ResponseWriter, r *http.Request, user string) {
	if r.Method != http.MethodDelete {
		list, err := b.devices(user)
		if err != nil {
			fail(w, 500, "cannot list devices")
			return
		}
		reply(w, 200, list)
		return
	}
	id := r.PathValue("device")
	result, err := b.db.ExecContext(r.Context(), "DELETE FROM devices WHERE user_id=? AND id=?", user, id)
	if err != nil {
		fail(w, 500, "cannot revoke device")
		return
	}
	if n, _ := result.RowsAffected(); n != 1 {
		fail(w, 404, "unknown device")
		return
	}
	b.disconnect(id)
	w.WriteHeader(204)
}
