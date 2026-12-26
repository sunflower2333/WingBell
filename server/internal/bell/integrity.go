package bell

import (
	"database/sql"
	"strings"
)

// Releases up to 0.1.5 could lose foreign key enforcement while running. Rows
// that deleting a user or device left behind must not grant access again.
func removeOrphans(db *sql.DB) error {
	for {
		rows, err := db.Query(`SELECT "table",rowid FROM pragma_foreign_key_check`)
		if err != nil {
			return err
		}
		type orphan struct {
			table string
			row   int64
		}
		var found []orphan
		for rows.Next() {
			var o orphan
			if err = rows.Scan(&o.table, &o.row); err != nil {
				rows.Close()
				return err
			}
			found = append(found, o)
		}
		rows.Close()
		if err = rows.Err(); err != nil || len(found) == 0 {
			return err
		}
		tx, err := db.Begin()
		if err != nil {
			return err
		}
		for _, o := range found {
			if _, err = tx.Exec(`DELETE FROM "`+strings.ReplaceAll(o.table, `"`, `""`)+`" WHERE rowid=?`, o.row); err != nil {
				tx.Rollback()
				return err
			}
		}
		if err = tx.Commit(); err != nil {
			return err
		}
	}
}

// Record the account that owns each message, so deleting a user also deletes
// message bodies. The columns stay optional for a rollback to an older server.
func migrateMessages(db *sql.DB) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var exists bool
	if err = tx.QueryRow("SELECT EXISTS(SELECT 1 FROM pragma_table_info('messages') WHERE name='user_id')").Scan(&exists); err != nil {
		return err
	}
	if !exists {
		if _, err = tx.Exec(`ALTER TABLE messages ADD COLUMN user_id TEXT REFERENCES users(id) ON DELETE CASCADE;
 ALTER TABLE messages ADD COLUMN size INTEGER NOT NULL DEFAULT 0;
 CREATE INDEX messages_user ON messages(user_id,size)`); err != nil {
			return err
		}
	}
	if _, err = tx.Exec("CREATE INDEX IF NOT EXISTS messages_arrival ON messages(user_id,id)"); err != nil {
		return err
	}
	if err = tx.QueryRow("SELECT EXISTS(SELECT 1 FROM messages WHERE user_id IS NULL)").Scan(&exists); err != nil {
		return err
	}
	if !exists {
		return tx.Commit()
	}
	// Environment keys always belong to the administrator. Whatever remains
	// unassigned came from a deleted user or key and is in nobody's inbox.
	if _, err = tx.Exec(`UPDATE messages SET size=length(CAST(spec AS BLOB)),user_id=coalesce(
 (SELECT user_id FROM user_posts WHERE msg=messages.id),
 (SELECT user_id FROM peer_messages WHERE msg=messages.id),
 (SELECT user_id FROM api_keys WHERE 'key:'||id=messages.agent),
 CASE WHEN substr(agent,1,4)<>'key:' AND hex(agent) NOT LIKE '00%' THEN ? END,
 (SELECT v.user_id FROM deliveries d JOIN devices v ON v.id=d.device WHERE d.msg=messages.id LIMIT 1))
 WHERE user_id IS NULL`, ownerID); err != nil {
		return err
	}
	if _, err = tx.Exec("DELETE FROM messages WHERE user_id IS NULL"); err != nil {
		return err
	}
	return tx.Commit()
}
