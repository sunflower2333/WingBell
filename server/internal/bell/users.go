package bell

import (
	"crypto/hmac"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"net/http"
	"strings"
	"unicode"
	"unicode/utf8"
)

const ownerID = "owner"

// Preserve the original administrator account and its keys. Ordinary devices
// predate user accounts, so isolate each one rather than guessing who shares it.
func migrateUsers(db *sql.DB) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var exists bool
	if err = tx.QueryRow("SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='users')").Scan(&exists); err != nil {
		return err
	}
	if exists {
		return tx.Commit()
	}
	_, err = tx.Exec(`
 CREATE TABLE users(id TEXT PRIMARY KEY, name TEXT NOT NULL COLLATE NOCASE UNIQUE, created INTEGER NOT NULL);
 INSERT INTO users VALUES('owner','Administrator',unixepoch());
 ALTER TABLE devices ADD COLUMN user_id TEXT REFERENCES users(id) ON DELETE CASCADE;
 ALTER TABLE api_keys ADD COLUMN user_id TEXT REFERENCES users(id) ON DELETE CASCADE;
 ALTER TABLE grants ADD COLUMN user_id TEXT REFERENCES users(id) ON DELETE CASCADE;
 CREATE INDEX devices_user ON devices(user_id);
 CREATE INDEX keys_user ON api_keys(user_id);
 CREATE INDEX grants_user ON grants(user_id);
 UPDATE api_keys SET user_id='owner';
 UPDATE devices SET user_id='owner' WHERE id IN (SELECT device FROM admin_devices);
 INSERT INTO users SELECT id,'User · ' || id,unixepoch() FROM devices WHERE user_id IS NULL;
 UPDATE devices SET user_id=id WHERE user_id IS NULL;`)
	if err != nil {
		return err
	}
	return tx.Commit()
}

type userInfo struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Devices int    `json:"devices"`
	Codes   int    `json:"codes"`
}

func (b *Bell) listUsers(w http.ResponseWriter, r *http.Request) {
	rows, err := b.db.QueryContext(r.Context(), `SELECT u.id,u.name,
 (SELECT count(*) FROM devices WHERE user_id=u.id),
 (SELECT count(*) FROM grants WHERE user_id=u.id AND expires>?)
 FROM users u WHERE u.id<>? ORDER BY u.created DESC,u.name`, now(), ownerID)
	if err != nil {
		fail(w, 500, "cannot list users")
		return
	}
	defer rows.Close()
	users := []userInfo{}
	for rows.Next() {
		var user userInfo
		if err = rows.Scan(&user.ID, &user.Name, &user.Devices, &user.Codes); err != nil {
			fail(w, 500, "cannot read user")
			return
		}
		users = append(users, user)
	}
	if rows.Err() != nil {
		fail(w, 500, "cannot read users")
		return
	}
	reply(w, 200, users)
}

func readName(r *http.Request) string {
	var input struct {
		Name string `json:"name"`
	}
	if !decode(r, &input) {
		return ""
	}
	n := strings.TrimSpace(input.Name)
	if utf8.RuneCountInString(n) > 64 || strings.IndexFunc(n, unicode.IsControl) >= 0 {
		return ""
	}
	return n
}

func (b *Bell) createUser(w http.ResponseWriter, r *http.Request) {
	name := readName(r)
	if name == "" {
		fail(w, 400, "invalid name")
		return
	}
	u := userInfo{ID: random(16), Name: name}
	result, err := b.db.ExecContext(r.Context(), "INSERT INTO users(id,name,created) VALUES(?,?,?) ON CONFLICT(name) DO NOTHING", u.ID, u.Name, now())
	if err != nil {
		fail(w, 500, "cannot create user")
		return
	}
	if n, _ := result.RowsAffected(); n == 0 {
		fail(w, 409, "name already in use")
		return
	}
	reply(w, 201, u)
}

func (b *Bell) deleteUser(w http.ResponseWriter, r *http.Request) {
	user := r.PathValue("user")
	b.keysMu.Lock()
	defer b.keysMu.Unlock()
	result, err := b.db.ExecContext(r.Context(), "DELETE FROM users WHERE id=? AND id<>?", user, ownerID)
	if err != nil {
		fail(w, 500, "cannot delete user")
		return
	}
	if n, _ := result.RowsAffected(); n == 0 {
		fail(w, 404, "unknown user")
		return
	}
	for digest, k := range b.keys {
		if k.user == user {
			delete(b.keys, digest)
		}
	}
	b.mu.Lock()
	for ch, s := range b.sockets {
		if s.user == user {
			close(ch)
			delete(b.sockets, ch)
			delete(b.phones, s.device)
		}
	}
	b.mu.Unlock()
	delete(b.accounts, user)
	w.WriteHeader(204)
}

// Admins may reopen unused invitations. Store only a random ID and the
// redemption digest. The server-only secret reconstructs the code on demand.
func (b *Bell) inviteCode(id string) string {
	mac := hmac.New(sha256.New, b.inviteKey)
	mac.Write([]byte("wingbell/invite/v1/" + id))
	return hex.EncodeToString(mac.Sum(nil)[:16])
}

func (b *Bell) userCodes(w http.ResponseWriter, r *http.Request) {
	user := r.PathValue("user")
	var name string
	err := b.db.QueryRowContext(r.Context(), "SELECT name FROM users WHERE id=? AND id<>?", user, ownerID).Scan(&name)
	if errors.Is(err, sql.ErrNoRows) {
		fail(w, 404, "unknown user")
		return
	}
	if err != nil {
		fail(w, 500, "cannot read user")
		return
	}
	if r.Method == "POST" {
		id := random(16)
		grant, err := saveGrant(b.db, grantInfo{ID: id, Name: name, Expires: now() + 600, Code: b.inviteCode(id), Replaces: r.PathValue("device")}, "", user)
		if errors.Is(err, sql.ErrNoRows) {
			fail(w, 404, "unknown device")
			return
		}
		if err != nil {
			fail(w, 500, "cannot create code")
			return
		}
		reply(w, 201, grant)
		return
	}
	rows, err := b.db.QueryContext(r.Context(), `SELECT i.id,g.expires,g.hash,coalesce(g.replaces_device,'') FROM grants g JOIN grant_info i ON g.hash=i.digest
 WHERE g.user_id=? AND g.expires>? ORDER BY g.rowid DESC`, user, now())
	if err != nil {
		fail(w, 500, "cannot list codes")
		return
	}
	defer rows.Close()
	list := []grantInfo{}
	for rows.Next() {
		var g grantInfo
		var digest string
		if rows.Scan(&g.ID, &g.Expires, &digest, &g.Replaces) != nil {
			fail(w, 500, "cannot read code")
			return
		}
		g.Name = name
		g.Code = b.inviteCode(g.ID)
		if hash(g.Code) == digest {
			list = append(list, g)
		}
	}
	if rows.Err() != nil {
		fail(w, 500, "cannot read codes")
		return
	}
	reply(w, 200, list)
}

func (b *Bell) revokeUserCode(w http.ResponseWriter, r *http.Request) {
	result, err := b.db.ExecContext(r.Context(), "DELETE FROM grants WHERE user_id=? AND hash=(SELECT digest FROM grant_info WHERE id=?)", r.PathValue("user"), r.PathValue("id"))
	if err != nil {
		fail(w, 500, "cannot revoke code")
		return
	}
	if n, _ := result.RowsAffected(); n != 1 {
		fail(w, 404, "unknown code")
		return
	}
	w.WriteHeader(204)
}

func (b *Bell) member(f authenticated) http.HandlerFunc {
	return b.device(func(w http.ResponseWriter, r *http.Request, id string) {
		var user string
		if b.db.QueryRow("SELECT user_id FROM devices WHERE id=?", id).Scan(&user) != nil || user == "" {
			fail(w, 401, "unpaired device")
			return
		}
		f(w, r, user)
	})
}
