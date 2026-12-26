package bell

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"net/http"
	"slices"
	"sort"
	"strings"

	"github.com/skip2/go-qrcode"
	"golang.org/x/time/rate"
)

type keyInfo struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Created int64  `json:"created"`
	Legacy  bool   `json:"legacy"`
	Device  string `json:"device,omitempty"`
	// The device that created this key is no longer paired.
	Removed bool `json:"device_removed,omitempty"`
}

// A key's display name never grants access to another key's history.
type apiKey struct {
	keyInfo
	user    string
	owner   string
	limit   *rate.Limiter
	account *rate.Limiter // Shared by all keys of one user.
	handler http.Handler
}

func (b *Bell) register(info keyInfo, digest, user string) {
	owner := "key:" + info.ID
	if info.Legacy {
		owner = info.Name
	}
	account := b.accounts[user]
	if account == nil {
		account = rate.NewLimiter(10, 100)
		b.accounts[user] = account
	}
	key := &apiKey{keyInfo: info, user: user, owner: owner, limit: rate.NewLimiter(2, 20), account: account}
	key.handler = b.mcpHandler(key, digest)
	b.keys[digest] = key
}

func (b *Bell) loadKeys(agents map[string]string) error {
	rows, err := b.db.Query("SELECT k.id,k.name,k.digest,k.created,k.user_id,coalesce(k.device,'') FROM api_keys k JOIN users u ON u.id=k.user_id")
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var info keyInfo
		var digest, user string
		if err := rows.Scan(&info.ID, &info.Name, &digest, &info.Created, &user, &info.Device); err != nil {
			return err
		}
		b.register(info, digest, user)
	}
	if err := rows.Err(); err != nil {
		return err
	}
	for name, secret := range agents {
		digest := hash(secret)
		if strings.HasPrefix(name, "key:") || name == "" || len(name) > 64 || len(secret) < 32 || strings.ContainsAny(secret, " \t\r\n") || b.keys[digest] != nil {
			return errors.New("use distinct agent keys of at least 32 characters")
		}
		var blocked bool
		if err := b.db.QueryRow("SELECT EXISTS(SELECT 1 FROM revoked_env_keys WHERE digest=?)", digest).Scan(&blocked); err != nil {
			return err
		}
		if !blocked {
			b.register(keyInfo{ID: "env-" + digest[:16], Name: name, Legacy: true}, digest, ownerID)
		}
	}
	return nil
}

func (b *Bell) listKeys(w http.ResponseWriter, r *http.Request, user string) {
	devices, err := b.devices(user)
	if err != nil {
		fail(w, 500, "cannot list keys")
		return
	}
	b.keysMu.RLock()
	keys := make([]keyInfo, 0, len(b.keys))
	for _, k := range b.keys {
		if k.user == user {
			info := k.keyInfo
			info.Removed = info.Device != "" && !slices.ContainsFunc(devices, func(d Device) bool { return d.ID == info.Device })
			keys = append(keys, info)
		}
	}
	b.keysMu.RUnlock()
	sort.Slice(keys, func(i, j int) bool {
		if keys[i].Created == keys[j].Created {
			return keys[i].ID < keys[j].ID
		}
		return keys[i].Created > keys[j].Created
	})
	reply(w, 200, keys)
}

func (b *Bell) createKey(w http.ResponseWriter, r *http.Request, device string) {
	name := readName(r)
	if name == "" {
		fail(w, 400, "invalid name")
		return
	}
	secret := "wb_" + random(32)
	digest := hash(secret)
	info := keyInfo{ID: random(32), Name: name, Created: now(), Device: device}
	b.keysMu.Lock()
	defer b.keysMu.Unlock()
	// The device may have been revoked while this request waited for the lock.
	var user string
	if b.db.QueryRowContext(r.Context(), "SELECT user_id FROM devices WHERE id=?", device).Scan(&user) != nil {
		fail(w, 401, "unpaired device")
		return
	}
	count := 0
	for _, k := range b.keys {
		if k.user == user {
			count++
		}
	}
	if count >= maxKeys {
		fail(w, 409, "key limit reached, revoke an unused key first")
		return
	}
	if _, err := b.db.ExecContext(r.Context(), "INSERT INTO api_keys(id,name,digest,created,user_id,device) VALUES(?,?,?,?,?,?)", info.ID, name, digest, info.Created, user, device); err != nil {
		fail(w, 500, "could not create key")
		return
	}
	b.register(info, digest, user)
	reply(w, 201, struct {
		keyInfo
		Key string `json:"key"`
	}{info, secret})
}

func (b *Bell) revokeKey(w http.ResponseWriter, r *http.Request, user string) {
	id := r.PathValue("id")
	b.keysMu.Lock()
	defer b.keysMu.Unlock()
	for digest, k := range b.keys {
		if k.user != user || k.ID != id {
			continue
		}
		var err error
		if k.Legacy {
			_, err = b.db.ExecContext(r.Context(), "INSERT OR IGNORE INTO revoked_env_keys(digest) VALUES(?)", digest)
		} else {
			_, err = b.db.ExecContext(r.Context(), "DELETE FROM api_keys WHERE id=?", id)
		}
		if err != nil {
			fail(w, 500, "could not revoke key")
			return
		}
		delete(b.keys, digest)
		// Recheck both this key and callers waiting for mail from it.
		b.wakeReaders(user)
		w.WriteHeader(http.StatusNoContent)
		return
	}
	fail(w, 404, "unknown key")
}

func (b *Bell) configureAdmin(token string) error {

	b.adminDigest = ""
	if token != "" {
		if len(token) < 32 || len(token) > 512 || strings.IndexFunc(token, func(r rune) bool { return r < 33 || r > 126 }) >= 0 {
			return errors.New("WINGBELL_ADMIN_TOKEN must contain 32 to 512 printable ASCII characters without spaces")
		}
		b.adminDigest = hash(token)
		key := sha256.Sum256([]byte("wingbell/invites/v1/" + token))
		b.inviteKey = key[:]
		if b.keys[b.adminDigest] != nil {
			return errors.New("use a separate admin token, distinct from agent keys")
		}
	}
	// A rotated administrator must not retain access to the owner's keys.
	tx, err := b.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.Exec("CREATE TABLE IF NOT EXISTS invite_config(id INTEGER PRIMARY KEY,verifier TEXT NOT NULL)"); err != nil {
		return err
	}
	if _, err = tx.Exec("DELETE FROM grants WHERE user_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM invite_config WHERE verifier=?)", b.adminDigest); err != nil {
		return err
	}
	if _, err = tx.Exec("INSERT OR REPLACE INTO invite_config VALUES(1,?)", b.adminDigest); err != nil {
		return err
	}
	if _, err = tx.Exec("DELETE FROM grants WHERE hash IN (SELECT digest FROM grant_info WHERE verifier<>'' AND verifier<>?)", b.adminDigest); err != nil {
		return err
	}
	if _, err = tx.Exec(`INSERT INTO users(id,name,created)
 SELECT id,'User · '||id,unixepoch() FROM devices WHERE id IN(SELECT device FROM admin_devices WHERE verifier<>?)`, b.adminDigest); err != nil {
		return err
	}
	if _, err = tx.Exec("UPDATE devices SET user_id=id WHERE id IN(SELECT device FROM admin_devices WHERE verifier<>?)", b.adminDigest); err != nil {
		return err
	}
	if _, err = tx.Exec("DELETE FROM admin_devices WHERE verifier<>?", b.adminDigest); err != nil {
		return err
	}
	return tx.Commit()
}

// BootstrapCode is called once before accepting connections.
func (b *Bell) BootstrapCode() (string, error) {
	if b.adminDigest == "" {
		return "", nil
	}
	var hasAdmin bool
	if err := b.db.QueryRow("SELECT EXISTS(SELECT 1 FROM admin_devices WHERE verifier=?)", b.adminDigest).Scan(&hasAdmin); err != nil || hasAdmin {
		return "", err
	}
	grant, err := issueGrant(b.db, "Bootstrap", b.adminDigest)
	return grant.Code, err
}

func (b *Bell) isAdmin(id string) bool {
	var ok bool
	return b.adminDigest != "" && b.db.QueryRow("SELECT EXISTS(SELECT 1 FROM admin_devices WHERE device=? AND verifier=?)", id, b.adminDigest).Scan(&ok) == nil && ok
}

func (b *Bell) admin(next http.HandlerFunc) http.HandlerFunc {
	return b.device(func(w http.ResponseWriter, r *http.Request, id string) {
		if !b.isAdmin(id) {
			fail(w, 403, "admin device required")
			return
		}
		next(w, r)
	})
}

func (b *Bell) listCodes(w http.ResponseWriter, r *http.Request) {
	rows, err := b.db.Query("SELECT i.id,i.name,g.expires,i.verifier<>'' FROM grants g JOIN grant_info i ON g.hash=i.digest WHERE g.expires>? ORDER BY g.expires DESC", now())
	if err != nil {
		fail(w, 500, "could not list pairing codes")
		return
	}
	defer rows.Close()
	codes := []grantInfo{}
	for rows.Next() {
		var code grantInfo
		if err = rows.Scan(&code.ID, &code.Name, &code.Expires, &code.Admin); err != nil {
			fail(w, 500, "could not read pairing code")
			return
		}
		codes = append(codes, code)
	}
	if rows.Err() != nil {
		fail(w, 500, "could not list pairing codes")
		return
	}
	reply(w, 200, codes)
}

func (b *Bell) createCode(w http.ResponseWriter, r *http.Request) {
	name := readName(r)
	if name == "" {
		fail(w, 400, "invalid name")
		return
	}
	code, err := issueGrant(b.db, name, "")
	if err != nil {
		fail(w, 500, "could not issue pairing code")
		return
	}
	if b.PublicURL != "" {
		raw, _ := json.Marshal(map[string]string{"url": b.PublicURL, "code": code.Code})
		code.QR, err = qrcode.Encode(string(raw), qrcode.Medium, 384)
		if err != nil {
			fail(w, 500, "could not encode QR")
			return
		}
	}
	reply(w, 201, code)
}

func (b *Bell) revokeCode(w http.ResponseWriter, r *http.Request) {
	result, err := b.db.Exec("DELETE FROM grants WHERE hash=(SELECT digest FROM grant_info WHERE id=?)", r.PathValue("id"))
	if err != nil {
		fail(w, 500, "could not revoke pairing code")
		return
	}
	if n, _ := result.RowsAffected(); n != 1 {
		fail(w, 404, "unknown pairing code")
		return
	}
	w.WriteHeader(204)
}
