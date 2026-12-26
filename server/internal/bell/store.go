// Package bell implements the multi-user WingBell inbox.
package bell

import (
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"
	"unicode/utf8"

	_ "modernc.org/sqlite"
)

const schema = `
PRAGMA journal_mode=WAL;
CREATE TABLE IF NOT EXISTS api_keys(
 id TEXT PRIMARY KEY, name TEXT NOT NULL, digest TEXT UNIQUE NOT NULL, created INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS revoked_env_keys(digest TEXT PRIMARY KEY);
CREATE TABLE IF NOT EXISTS grants(hash TEXT PRIMARY KEY, expires INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS grant_info(
 digest TEXT PRIMARY KEY REFERENCES grants(hash) ON DELETE CASCADE,
 id TEXT UNIQUE NOT NULL, name TEXT NOT NULL, verifier TEXT NOT NULL);
INSERT OR IGNORE INTO grant_info(digest,id,name,verifier)
 SELECT hash,lower(hex(randomblob(16))),'CLI','' FROM grants;
CREATE TABLE IF NOT EXISTS devices(
 id TEXT PRIMARY KEY, hash TEXT UNIQUE NOT NULL, created_at INTEGER NOT NULL DEFAULT 0,
 tokens TEXT NOT NULL DEFAULT '{}', private INTEGER NOT NULL DEFAULT 1);
CREATE TABLE IF NOT EXISTS admin_devices(
 device TEXT PRIMARY KEY REFERENCES devices ON DELETE CASCADE, verifier TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS messages(
 id INTEGER PRIMARY KEY AUTOINCREMENT, agent TEXT NOT NULL, nonce TEXT NOT NULL, spec TEXT NOT NULL,
 created INTEGER NOT NULL, expires INTEGER NOT NULL, UNIQUE(agent,nonce));
CREATE INDEX IF NOT EXISTS messages_expiry ON messages(expires);
CREATE TABLE IF NOT EXISTS peer_messages(
 msg INTEGER PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
 user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
 sender TEXT NOT NULL, sender_name TEXT NOT NULL, recipient TEXT NOT NULL, group_id TEXT NOT NULL, recipient_name TEXT NOT NULL, subject TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS peer_inbox ON peer_messages(user_id,recipient,msg);
-- One group message and mail event, with a per-recipient address and receipt.
CREATE TABLE IF NOT EXISTS peer_targets(
 msg INTEGER NOT NULL REFERENCES peer_messages(msg) ON DELETE CASCADE,
 receiver TEXT NOT NULL, sender TEXT NOT NULL, recipient TEXT NOT NULL, ref TEXT NOT NULL,
 received INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(msg,receiver));
-- A device receipt and a recipient agent fetching its mail are independent.
CREATE TABLE IF NOT EXISTS peer_delivery(
 msg INTEGER PRIMARY KEY REFERENCES peer_messages(msg) ON DELETE CASCADE,
 recipient_ref TEXT NOT NULL DEFAULT '', avatar TEXT NOT NULL DEFAULT '', received INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS peer_groups(
 id TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE, name TEXT NOT NULL, created INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS peer_members(
 group_id TEXT NOT NULL REFERENCES peer_groups(id) ON DELETE CASCADE,
 key_id TEXT NOT NULL, source_msg INTEGER NOT NULL, channel TEXT NOT NULL, ref TEXT NOT NULL, PRIMARY KEY(group_id,key_id));
CREATE INDEX IF NOT EXISTS peer_members_key ON peer_members(key_id,group_id);
CREATE TABLE IF NOT EXISTS user_posts(
 msg INTEGER PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
 user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
 group_id TEXT NOT NULL, fingerprint TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS user_targets(
 msg INTEGER NOT NULL REFERENCES user_posts(msg) ON DELETE CASCADE,
 key_id TEXT NOT NULL, ref TEXT NOT NULL, channel TEXT NOT NULL,
 received INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(msg,key_id));
CREATE INDEX IF NOT EXISTS user_target_key ON user_targets(key_id,msg);
CREATE TRIGGER IF NOT EXISTS drop_key_membership AFTER DELETE ON api_keys BEGIN
 DELETE FROM peer_members WHERE key_id=OLD.id;
END;
CREATE TRIGGER IF NOT EXISTS drop_env_membership AFTER INSERT ON revoked_env_keys BEGIN
 DELETE FROM peer_members WHERE key_id='env-'||substr(NEW.digest,1,16);
END;
CREATE TABLE IF NOT EXISTS message_avatars(
 msg INTEGER PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
 agent TEXT NOT NULL, channel TEXT NOT NULL, avatar TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS avatar_history ON message_avatars(agent,channel,msg DESC);
CREATE TABLE IF NOT EXISTS conversation_avatars(
 revision INTEGER PRIMARY KEY AUTOINCREMENT, user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
 agent TEXT NOT NULL, channel TEXT NOT NULL, avatar TEXT NOT NULL, UNIQUE(user_id,agent,channel));
CREATE INDEX IF NOT EXISTS avatar_sync ON conversation_avatars(user_id,revision);
CREATE TABLE IF NOT EXISTS deliveries(
 msg INTEGER REFERENCES messages ON DELETE CASCADE, device TEXT REFERENCES devices ON DELETE CASCADE,
 state TEXT NOT NULL, route TEXT NOT NULL DEFAULT '', due INTEGER NOT NULL, tries INTEGER NOT NULL DEFAULT 0,
 PRIMARY KEY(msg,device));
CREATE INDEX IF NOT EXISTS inbox ON deliveries(device,msg);
CREATE INDEX IF NOT EXISTS jobs ON deliveries(state,due);
CREATE TABLE IF NOT EXISTS replies(
 msg INTEGER NOT NULL, device TEXT NOT NULL, text TEXT NOT NULL,
 PRIMARY KEY(msg,device), FOREIGN KEY(msg,device) REFERENCES deliveries(msg,device) ON DELETE CASCADE);
-- Late replies and peer messages share an arrival cursor independent of the
-- original message ID. Never duplicate bodies or return device identities.
CREATE TABLE IF NOT EXISTS mail_events(
 id INTEGER PRIMARY KEY AUTOINCREMENT, msg INTEGER NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
 device TEXT, created INTEGER NOT NULL, UNIQUE(msg,device),
 FOREIGN KEY(msg,device) REFERENCES replies(msg,device) ON DELETE CASCADE);
CREATE TRIGGER IF NOT EXISTS peer_arrived AFTER INSERT ON peer_messages BEGIN
 INSERT INTO mail_events(msg,created) VALUES(NEW.msg,unixepoch());
END;
CREATE TRIGGER IF NOT EXISTS answer_arrived AFTER INSERT ON replies BEGIN
 INSERT INTO mail_events(msg,device,created) VALUES(NEW.msg,NEW.device,unixepoch());
END;
`

func Open(file string) (*sql.DB, error) {
	// These settings belong to one connection. An interrupted query makes the
	// pool replace it, so the driver must apply them to each new connection.
	separator := "?"
	if strings.Contains(file, "?") {
		separator = "&"
	}
	db, err := sql.Open("sqlite", file+separator+"_pragma=busy_timeout(5000)&_pragma=foreign_keys(1)")
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	if _, err = db.Exec(schema); err != nil {
		db.Close()
		return nil, err
	}
	if err = migrateUsers(db); err != nil {
		db.Close()
		return nil, err
	}
	if err = migrateDevices(db); err != nil {
		db.Close()
		return nil, err
	}
	if err = removeOrphans(db); err != nil {
		db.Close()
		return nil, err
	}
	if err = migrateMessages(db); err != nil {
		db.Close()
		return nil, err
	}
	return db, nil
}

func random(n int) string {
	v := make([]byte, n)
	if _, err := rand.Read(v); err != nil {
		panic(err)
	}
	return hex.EncodeToString(v)
}
func hash(s string) string { return fmt.Sprintf("%x", sha256.Sum256([]byte(s))) }
func now() int64           { return time.Now().Unix() }

type grantInfo struct {
	Replaces string `json:"replaces_device,omitempty"`
	ID       string `json:"id"`
	Name     string `json:"name"`
	Expires  int64  `json:"expires"`
	Admin    bool   `json:"admin"`
	Code     string `json:"code,omitempty"`
	QR       []byte `json:"qr,omitempty"`
}

func issueGrant(db *sql.DB, name, verifier string) (grantInfo, error) {
	grant := grantInfo{ID: random(16), Name: name, Expires: now() + 600, Admin: verifier != "", Code: random(16)}
	return saveGrant(db, grant, verifier, nil)
}
func saveGrant(db *sql.DB, grant grantInfo, verifier string, user any) (grantInfo, error) {
	tx, err := db.Begin()
	if err != nil {
		return grantInfo{}, err
	}
	defer tx.Rollback()
	if verifier != "" {
		if _, err = tx.Exec("DELETE FROM grants WHERE hash IN (SELECT digest FROM grant_info WHERE verifier<>'')"); err != nil {
			return grantInfo{}, err
		}
	}
	digest := hash(grant.Code)
	if grant.Replaces != "" {
		// Reissuing a replacement invalidates only the previous code for this device.
		if _, err = tx.Exec("DELETE FROM grants WHERE user_id=? AND replaces_device=?", user, grant.Replaces); err != nil {
			return grantInfo{}, err
		}
		res, err := tx.Exec(`INSERT INTO grants(hash,expires,user_id,replaces_device)
 SELECT ?,?,user_id,id FROM devices WHERE id=? AND user_id=? AND user_id<>?`, digest, grant.Expires, grant.Replaces, user, ownerID)
		if err != nil {
			return grantInfo{}, err
		}
		if n, _ := res.RowsAffected(); n != 1 {
			return grantInfo{}, sql.ErrNoRows
		}
	} else if _, err = tx.Exec("INSERT INTO grants(hash,expires,user_id) VALUES(?,?,?)", digest, grant.Expires, user); err != nil {
		return grantInfo{}, err
	}
	if _, err = tx.Exec("INSERT INTO grant_info(digest,id,name,verifier) VALUES(?,?,?,?)", digest, grant.ID, grant.Name, verifier); err != nil {
		return grantInfo{}, err
	}
	return grant, tx.Commit()
}
func Grant(db *sql.DB) (string, error) {
	g, err := issueGrant(db, "CLI", "")
	return g.Code, err
}

func AdminGrant(db *sql.DB, token string) (string, error) {
	if token == "" {
		return "", errors.New("set WINGBELL_ADMIN_TOKEN to match the running server")
	}
	g, err := issueGrant(db, "CLI", hash(token))
	return g.Code, err
}

func Revoke(db *sql.DB, id string) error {
	res, err := db.Exec("DELETE FROM devices WHERE id=?", id)
	if err != nil {
		return err
	}
	n, err := res.RowsAffected()
	if n == 0 {
		return errors.New("unknown device")
	}
	return err
}

type Pair struct {
	Code     string `json:"code"`
	Name     string `json:"name"`
	Platform string `json:"platform"`
}
type Session struct {
	UserID string `json:"user_id"`
	Admin  bool   `json:"admin"`
	ID     string `json:"id"`
	Token  string `json:"token"`
}

func (b *Bell) pair(p Pair) (Session, error) {
	var out Session
	// Older clients include these fields. Never persist device names or platforms.
	if len(p.Name) > 96 || (p.Platform != "" && p.Platform != "android" && p.Platform != "ios") {
		return out, errors.New("invalid device")
	}
	tx, err := b.db.Begin()
	if err != nil {
		return out, err
	}
	defer tx.Rollback()
	digest := hash(p.Code)
	var verifier, user, name, replaced string
	if err := tx.QueryRow(`SELECT i.verifier,coalesce(g.user_id,''),i.name,coalesce(g.replaces_device,'')
 FROM grant_info i JOIN grants g ON g.hash=i.digest WHERE i.digest=?`, digest).Scan(&verifier, &user, &name, &replaced); err != nil {
		return out, errors.New("invalid pairing code")
	}
	admin := verifier != ""
	if admin && verifier != b.adminDigest {
		return out, errors.New("invalid admin pairing code")
	}
	res, err := tx.Exec("DELETE FROM grants WHERE hash=? AND expires>?", digest, now())
	if err != nil {
		return out, err
	}
	if n, _ := res.RowsAffected(); n != 1 {
		return out, errors.New("invalid or expired code")
	}
	if admin {
		user = ownerID
	} else if user == "" {
		// Codes issued by an older client or the CLI enroll a new ordinary user.
		user = random(16)
		if name == "CLI" {
			name = "User"
		}
		if _, err = tx.Exec("INSERT INTO users(id,name,created) VALUES(?,?,?)", user, name+" · "+user[:8], now()); err != nil {
			return out, err
		}
	}
	out = Session{UserID: user, ID: random(8), Token: random(32), Admin: admin}
	insert := "INSERT INTO devices(id,hash,user_id,created_at) VALUES(?,?,?,?)"
	if b.legacyDeviceColumns {
		insert = "INSERT INTO devices(id,hash,user_id,created_at,name,platform) VALUES(?,?,?,?,'','')"
	}
	if _, err = tx.Exec(insert, out.ID, hash(out.Token), user, now()); err != nil {
		return Session{}, err
	}
	if replaced != "" {
		res, err = tx.Exec("DELETE FROM devices WHERE id=? AND user_id=? AND user_id<>?", replaced, user, ownerID)
		if err != nil {
			return Session{}, err
		}
		if n, _ := res.RowsAffected(); n != 1 {
			return Session{}, errors.New("invalid replacement")
		}
	}
	if admin {
		if b.adminDigest == "" {
			return Session{}, errors.New("admin unavailable")
		}
		if _, err = tx.Exec("INSERT INTO admin_devices(device,verifier) VALUES(?,?)", out.ID, b.adminDigest); err != nil {
			return Session{}, err
		}
	}
	if err := tx.Commit(); err != nil {
		return Session{}, err
	}
	if replaced != "" {
		b.disconnect(replaced)
	}
	return out, nil
}

var avatarNames = []string{"robot", "fox", "cat", "panda", "owl", "penguin", "whale", "rocket", "planet", "star", "leaf", "bell", "books", "palette", "gear", "satellite", "initial"}

type Send struct {
	Display  string   `json:"display,omitempty" jsonschema:"Optional Android presentation: live for an active user task, done to finish it, alert for a banner, question for a reply."`
	Task     string   `json:"task_id,omitempty" jsonschema:"Stable ID within this session. Required for live and done. Optional for alerts and questions during a time-sensitive active task."`
	Choices  []string `json:"choices,omitempty" jsonschema:"Up to two short suggested replies to a question. Free text remains available."`
	Progress int      `json:"progress,omitempty" jsonschema:"Completion percentage from 0 to 100 for live updates."`
	Title    string   `json:"title" jsonschema:"Notification title"`
	Body     string   `json:"body" jsonschema:"Markdown body without secrets"`
	Image    string   `json:"image_base64,omitempty" jsonschema:"Optional single static PNG or JPEG as plain base64. Maximum 128 KiB decoded, 2048 pixels per side and 2097152 pixels total. Place it in body with ![description](cid:image) or omit the marker to append. Never use a path or URL."`
	Channel  string   `json:"channel,omitempty" jsonschema:"Session name. Reuse for all messages in this conversation."`
	Avatar   string   `json:"avatar,omitempty" jsonschema:"Local conversation icon. Pick a preset on the first message, omit to inherit for this key and channel, or use initial to reset. No uploads or URLs."`
	Priority string   `json:"priority,omitempty" jsonschema:"normal, high or urgent"`
	Nonce    string   `json:"idempotency_key,omitempty" jsonschema:"Stable event identifier. Reuse unchanged on retries."`
	TTL      int64    `json:"ttl_seconds,omitempty" jsonschema:"Lifetime in seconds, up to 2592000"`
}
type Message struct {
	FromUser     bool       `json:"from_user,omitempty"`
	Mentions     []string   `json:"mentions,omitempty"`
	MentionRefs  []string   `json:"mention_refs,omitempty"`
	Quote        *postQuote `json:"quote,omitempty"`
	PeerThread   string     `json:"peer_thread,omitempty"`
	PeerFrom     string     `json:"peer_from,omitempty"`
	PeerTo       string     `json:"peer_to,omitempty"`
	PeerToRef    string     `json:"peer_to_ref,omitempty"`
	PeerToAvatar string     `json:"peer_to_avatar,omitempty"`
	PeerReceived bool       `json:"peer_received,omitempty"`
	PeerSubject  string     `json:"peer_subject,omitempty"`
	AvatarRef    string     `json:"avatar_ref,omitempty"`
	ID           int64      `json:"id"`
	Created      int64      `json:"created"`
	Expires      int64      `json:"expires"`
	Send
}
type Receipt struct {
	ID        int64 `json:"id"`
	Duplicate bool  `json:"duplicate"`
	OwnerMail
}
type Device struct {
	ID        string `json:"id"`
	CreatedAt int64  `json:"created_at"`
	Keys      int    `json:"keys,omitempty"`
}
type DeliveryStatus struct {
	State             string   `json:"state"`
	Reply             string   `json:"reply,omitempty"`
	AdditionalReplies []string `json:"additional_replies,omitempty" jsonschema:"Other distinct answers in submission order."`
	OwnerMail
}

func (b *Bell) devices(user string) ([]Device, error) {
	out := []Device{}
	rows, err := b.db.Query(`SELECT id,created_at,(SELECT count(*) FROM api_keys k WHERE k.user_id=devices.user_id AND k.device=devices.id)
 FROM devices WHERE user_id=? ORDER BY created_at DESC,rowid DESC`, user)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var d Device
		if err = rows.Scan(&d.ID, &d.CreatedAt, &d.Keys); err != nil {
			return nil, err
		}
		out = append(out, d)
	}
	return out, rows.Err()
}
func (b *Bell) send(user, agent string, s Send) (Receipt, error) {
	return b.enqueue(user, agent, s, nil)
}

// The peer address and every device delivery commit with the same message.
func (b *Bell) enqueue(user, agent string, s Send, route *peerRoute) (Receipt, error) {
	var out Receipt
	if s.Avatar != "" && !slices.Contains(avatarNames, s.Avatar) {
		return out, errors.New("invalid avatar preset")
	}
	switch s.Display {
	case "live", "done":
		if strings.TrimSpace(s.Task) == "" || len(s.Task) > 128 {
			return out, errors.New("missing or invalid task ID")
		}
	case "question", "alert":
		if s.Task != "" && (strings.TrimSpace(s.Task) == "" || len(s.Task) > 128) {
			return out, errors.New("invalid task ID")
		}
	case "":
		if s.Task != "" {
			return out, errors.New("unexpected task ID")
		}
	default:
		return out, errors.New("invalid display")
	}
	if len(s.Choices) > 2 || (len(s.Choices) > 0 && s.Display != "question") {
		return out, errors.New("invalid reply choices")
	}
	for i, choice := range s.Choices {
		choice = strings.TrimSpace(choice)
		if choice == "" || utf8.RuneCountInString(choice) > 16 || strings.ContainsAny(choice, "\r\n\t") || (i == 1 && choice == s.Choices[0]) {
			return out, errors.New("invalid reply label")
		}
		s.Choices[i] = choice
	}
	if s.Progress < 0 || s.Progress > 100 || (s.Display != "live" && s.Progress != 0) {
		return out, errors.New("invalid progress")
	}
	s.Title = strings.TrimSpace(s.Title)
	if err := s.normalizeImage(); err != nil {
		return out, err
	}
	if s.Priority == "" {
		s.Priority = "normal"
	}
	s.Channel = strings.TrimSpace(s.Channel)
	if s.Channel == "" {
		s.Channel = "general"
	}
	if s.TTL == 0 {
		s.TTL = b.storage.ttl
		if s.Task != "" && s.Display != "done" {
			s.TTL = 900
		}
	}
	if s.Nonce == "" {
		s.Nonce = random(16)
	}
	if s.Title == "" || (route == nil && utf8.RuneCountInString(s.Title) > 120) || strings.TrimSpace(s.Body) == "" || len(s.Body) > 16384 ||
		len(s.Channel) > 96 || len(s.Nonce) > 128 || s.TTL < 1 || s.TTL > 2592000 ||
		(s.Priority != "normal" && s.Priority != "high" && s.Priority != "urgent") {
		return out, errors.New("invalid message, priority or TTL")
	}
	var payload any = s
	if route != nil && len(route.mentions) > 0 {
		payload = struct {
			Send
			Mentions []string `json:"mentions"`
			Refs     []string `json:"mention_refs"`
		}{s, route.mentions, route.mentionRefs}
	}
	spec, _ := json.Marshal(payload)
	tx, err := b.db.Begin()
	if err != nil {
		return out, err
	}
	defer tx.Rollback()
	stamp := now()
	res, err := tx.Exec("INSERT INTO messages(agent,nonce,spec,created,expires,user_id,size) VALUES(?,?,?,?,?,?,?) ON CONFLICT(agent,nonce) DO NOTHING", agent, s.Nonce, string(spec), stamp, stamp+s.TTL, user, len(spec))
	if err != nil {
		return out, err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		var original, recipient string
		if err = tx.QueryRow(`SELECT m.id,m.spec,COALESCE(p.recipient,'') FROM messages m
 LEFT JOIN peer_messages p ON p.msg=m.id WHERE m.agent=? AND m.nonce=?`, agent, s.Nonce).Scan(&out.ID, &original, &recipient); err != nil {
			return out, err
		}
		if original != string(spec) || (route == nil && recipient != "") || (route != nil && recipient != route.to.ID) {
			return Receipt{}, errors.New("idempotency key conflict")
		}
		out.Duplicate = true
		return out, nil
	}
	out.ID, err = res.LastInsertId()
	if err != nil {
		return out, err
	}
	var recipients []string
	avatarChannel := s.Channel
	if route != nil {
		avatarChannel = route.from.Name
		_, err = tx.Exec("INSERT INTO peer_messages(msg,user_id,sender,sender_name,recipient,group_id,recipient_name,subject) VALUES(?,?,?,?,?,?,?,?)",
			out.ID, user, route.from.ID, route.from.Name, route.to.ID, route.to.GroupID, route.to.Name, route.subject)
		if err != nil {
			return Receipt{}, err
		}
		for _, t := range route.broadcast {
			_, err = tx.Exec("INSERT INTO peer_targets(msg,receiver,sender,recipient,ref,channel) VALUES(?,?,?,?,?,?)",
				out.ID, t.receiver, t.sender, t.recipient, t.ref, t.channel)
			if err != nil {
				return Receipt{}, err
			}
			recipients = append(recipients, t.receiver)
		}
	}
	if route != nil && len(route.broadcast) == 0 {
		recipients = append(recipients, route.receiver)
		// Store the opaque avatar reference and preset at send time. Group
		// members may later be removed or share the same display name.
		_, err = tx.Exec(`INSERT INTO peer_delivery(msg,recipient_ref,avatar)
 VALUES(?,?,COALESCE((SELECT a.avatar FROM message_avatars a JOIN messages m ON m.id=a.msg
 WHERE a.agent=? AND a.channel=? AND m.expires>? ORDER BY a.msg DESC LIMIT 1),''))`,
			out.ID, avatarRef(route.recipientAgent, route.to.Name), route.recipientAgent, route.to.Name, stamp)
		if err != nil {
			return Receipt{}, err
		}
	}
	// Snapshot the preset separately so a retry still compares the original input.
	// The agent is the server-side key identifier, never a client-supplied name.
	if s.Avatar == "" {
		err = tx.QueryRow(`SELECT a.avatar FROM message_avatars a JOIN messages m ON m.id=a.msg
 WHERE a.agent=? AND a.channel=? AND m.expires>? ORDER BY a.msg DESC LIMIT 1`,
			agent, avatarChannel, stamp).Scan(&s.Avatar)
		if err != nil && err != sql.ErrNoRows {
			return out, err
		}
	}
	if s.Avatar != "" {
		if _, err = tx.Exec("INSERT INTO message_avatars(msg,agent,channel,avatar) VALUES(?,?,?,?)",
			out.ID, agent, avatarChannel, s.Avatar); err != nil {
			return out, err
		}
	}
	res, err = tx.Exec(`INSERT INTO deliveries(msg,device,state,due)
 SELECT ?,id,'queued',? FROM devices WHERE user_id=?`, out.ID, stamp+4, user)
	if err != nil {
		return out, err
	}
	if n, _ := res.RowsAffected(); n == 0 && route == nil {
		return Receipt{}, errors.New("inbox unavailable")
	}
	if s.Task != "" {
		// Replace only snapshots of this task addressed to the same devices.
		_, err = tx.Exec(`UPDATE deliveries SET state='superseded'
 WHERE state NOT IN ('read','received','superseded') AND device IN (SELECT id FROM devices WHERE user_id=?)
 AND msg IN (SELECT id FROM messages WHERE agent=? AND id<? AND expires>?
 AND json_extract(spec,'$.display') IN ('live','question','alert') AND json_extract(spec,'$.task_id')=?
 AND json_extract(spec,'$.channel')=?)`,
			user, agent, out.ID, stamp, s.Task, s.Channel)
		if err != nil {
			return Receipt{}, err
		}
	}
	// Resolve inherited avatars and create all deliveries before dropping any
	// earlier records the new message may depend on.
	if err = b.storage.check(tx, user, out.ID, stamp); err != nil {
		return Receipt{}, err
	}
	if err = tx.Commit(); err != nil {
		return Receipt{}, err
	}
	b.signal(user, recipients...)
	return out, nil
}

func (b *Bell) inbox(id string, after int64) ([]Message, error) {
	rows, err := b.db.Query(`SELECT m.id,m.spec,m.created,m.expires,COALESCE(a.avatar,''),m.agent,
 COALESCE(p.group_id,''),COALESCE(p.sender_name,''),COALESCE(p.recipient_name,''),COALESCE(p.subject,''),
 COALESCE(pd.recipient_ref,''),COALESCE(pd.avatar,''),COALESCE(pd.received,0),
 up.msg IS NOT NULL AND NOT EXISTS(SELECT 1 FROM user_targets t WHERE t.msg=m.id AND t.received=0)
 FROM deliveries d JOIN messages m ON m.id=d.msg LEFT JOIN message_avatars a ON a.msg=m.id
 LEFT JOIN peer_messages p ON p.msg=m.id
 LEFT JOIN peer_delivery pd ON pd.msg=m.id
 LEFT JOIN user_posts up ON up.msg=m.id
 WHERE d.device=? AND m.id>? AND m.expires>? AND d.state!='superseded' ORDER BY m.id LIMIT 50`, id, after, now())
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Message{}
	for rows.Next() {
		var m Message
		var spec, avatar, agent string
		var pickedUp bool
		if err = rows.Scan(&m.ID, &spec, &m.Created, &m.Expires, &avatar, &agent,
			&m.PeerThread, &m.PeerFrom, &m.PeerTo, &m.PeerSubject, &m.PeerToRef, &m.PeerToAvatar, &m.PeerReceived, &pickedUp); err != nil {
			return nil, err
		}
		if err = json.Unmarshal([]byte(spec), &m); err != nil {
			return nil, err
		}
		if m.FromUser {
			m.PeerReceived = pickedUp
			out = append(out, m)
			continue
		}
		m.Avatar = avatar
		if m.PeerThread == "" {
			m.AvatarRef = avatarRef(agent, m.Channel)
		} else {
			m.AvatarRef = avatarRef(agent, m.PeerFrom)
		}
		m.Nonce = ""
		out = append(out, m)
	}
	return out, rows.Err()
}

// A paired device may answer each unexpired question once, until the agent
// replaces it with a newer message of the same task. Identical network
// retries are safe. Only the agent that asked can read a device's answer.
func (b *Bell) answer(device string, id int64, text string) (bool, error) {
	tx, err := b.db.Begin()
	if err != nil {
		return false, err
	}
	defer tx.Rollback()
	res, err := tx.Exec(`INSERT INTO replies(msg,device,text)
 SELECT d.msg,d.device,? FROM deliveries d JOIN messages m ON d.msg=m.id
 WHERE d.msg=? AND d.device=? AND m.expires>? AND json_extract(m.spec,'$.display')='question'
 AND (EXISTS(SELECT 1 FROM replies r WHERE r.msg=d.msg AND r.device=d.device)
 OR (d.state!='superseded' AND NOT EXISTS(SELECT 1 FROM messages n WHERE n.agent=m.agent AND n.id>m.id
 AND json_extract(n.spec,'$.task_id')=json_extract(m.spec,'$.task_id')
 AND json_extract(n.spec,'$.channel')=json_extract(m.spec,'$.channel'))))
 ON CONFLICT(msg,device) DO UPDATE SET text=excluded.text WHERE replies.text=excluded.text`, text, id, device, now())
	if err != nil {
		return false, err
	}
	if n, err := res.RowsAffected(); n != 1 || err != nil {
		return false, err
	}
	_, err = tx.Exec(`UPDATE deliveries SET state='read',route=CASE WHEN route='' THEN 'sync' ELSE route END WHERE msg=? AND device=?`, id, device)
	if err != nil {
		return false, err
	}
	var user string
	if err = tx.QueryRow("SELECT user_id FROM devices WHERE id=?", device).Scan(&user); err != nil {
		return false, err
	}
	if err = tx.Commit(); err != nil {
		return false, err
	}
	b.wakeReaders(user)
	return true, nil
}

// Return a single account-level receipt. Keep device IDs, provider routes and
// fan-out counts private, even when devices are at different delivery stages.
func (b *Bell) status(agent string, id int64) (DeliveryStatus, error) {
	var out DeliveryStatus
	stamp := now()
	rows, err := b.db.Query(`SELECT coalesce(m.confirmed,''),
 CASE WHEN m.expires<=? AND d.state NOT IN ('read','received') THEN 'expired' ELSE coalesce(d.state,'') END,
 CASE WHEN m.expires>? THEN coalesce(r.text,'') ELSE '' END
 FROM messages m LEFT JOIN deliveries d ON m.id=d.msg LEFT JOIN replies r ON r.msg=d.msg AND r.device=d.device
 WHERE m.agent=? AND m.id=? ORDER BY r.rowid`, stamp, stamp, agent, id)
	if err != nil {
		return out, err
	}
	defer rows.Close()
	rank := map[string]int{"expired": 1, "superseded": 2, "failed": 3, "rejected": 4, "unknown": 5, "sync_only": 6, "queued": 7, "accepted": 8, "received": 9, "read": 10}
	seen := make(map[string]bool)
	for rows.Next() {
		var confirmed, state, answer string
		if err = rows.Scan(&confirmed, &state, &answer); err != nil {
			return DeliveryStatus{}, err
		}
		if rank[confirmed] > rank[state] {
			state = confirmed
		}
		if out.State == "" || rank[state] > rank[out.State] {
			out.State = state
		}
		if answer == "" || seen[answer] {
			continue
		}
		seen[answer] = true
		if out.Reply == "" {
			out.Reply = answer
		} else {
			out.AdditionalReplies = append(out.AdditionalReplies, answer)
		}
	}
	if err = rows.Err(); err != nil {
		return DeliveryStatus{}, err
	}
	if out.State == "" {
		return DeliveryStatus{}, errors.New("unknown message")
	}
	return out, nil
}
