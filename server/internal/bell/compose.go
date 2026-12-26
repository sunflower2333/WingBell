package bell

import (
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
)

type postInput struct {
	Source   int64    `json:"session_message_id"`
	Group    string   `json:"group_id"`
	Mentions []string `json:"mentions"`
	Quote    int64    `json:"quote_id"`
	Body     string   `json:"body"`
	Nonce    string   `json:"idempotency_key"`
}

type postQuote struct {
	ID     int64  `json:"message_id"`
	Author string `json:"author"`
	Text   string `json:"text"`
}

type postSpec struct {
	Send
	FromUser    bool       `json:"from_user"`
	PeerThread  string     `json:"peer_thread,omitempty"`
	AvatarRef   string     `json:"avatar_ref,omitempty"`
	Mentions    []string   `json:"mentions,omitempty"`
	MentionRefs []string   `json:"mention_refs,omitempty"`
	Quote       *postQuote `json:"quote,omitempty"`
}

// Resolve a direct conversation using the account's original delivery. A
// previous post remains a valid anchor after the original has expired.
func directSession(tx *sql.Tx, user string, mid int64, active map[string]*apiKey) (groupSession, string, bool) {
	var m groupSession
	var agent, avatar string
	err := tx.QueryRow(`SELECT m.agent,json_extract(m.spec,'$.channel'),coalesce(a.avatar,json_extract(m.spec,'$.avatar'),''),
 coalesce(t.key_id,''),coalesce(t.ref,'')
 FROM messages m JOIN deliveries d ON d.msg=m.id JOIN devices v ON v.id=d.device
 LEFT JOIN message_avatars a ON a.msg=m.id
 LEFT JOIN user_posts p ON p.msg=m.id LEFT JOIN user_targets t ON t.msg=m.id
 WHERE m.id=? AND v.user_id=? AND m.expires>? AND coalesce(p.group_id,'')=''
 AND NOT EXISTS(SELECT 1 FROM peer_messages WHERE msg=m.id) LIMIT 1`, mid, user, now()).Scan(&agent, &m.Channel, &avatar, &m.key, &m.Ref)
	if err != nil {
		return m, "", false
	}
	if m.key == "" {
		for _, k := range active {
			if k.owner == agent {
				m.key = k.ID
				m.Ref = avatarRef(agent, m.Channel)
				break
			}
		}
	}
	return m, avatar, active[m.key] != nil
}

// The device supplies only a message ID. Build a short plain-text snapshot
// from a delivered message in this exact thread, never client-supplied authors.
func quotedPost(tx *sql.Tx, user string, id int64, thread, ref string, targets []groupSession) (*postQuote, error) {
	var q postQuote
	var group, agent, channel, author, body, originalRef string
	var own bool
	err := tx.QueryRow(`SELECT coalesce(p.group_id,up.group_id,''),m.agent,json_extract(m.spec,'$.channel'),
 coalesce(p.sender_name,''),json_extract(m.spec,'$.body'),up.msg IS NOT NULL,coalesce(json_extract(m.spec,'$.avatar_ref'),'')
 FROM messages m JOIN deliveries d ON d.msg=m.id JOIN devices v ON v.id=d.device
 LEFT JOIN peer_messages p ON p.msg=m.id LEFT JOIN user_posts up ON up.msg=m.id
 WHERE m.id=? AND v.user_id=? AND m.expires>? LIMIT 1`, id, user, now()).Scan(&group, &agent, &channel, &author, &body, &own, &originalRef)
	if err != nil {
		return nil, err
	}
	sender := avatarRef(agent, channel)
	if author != "" {
		sender = avatarRef(agent, author)
	}
	if !own {
		originalRef = sender
	}
	if group != thread || (thread == "" && ref != originalRef) {
		return nil, errors.New("quote outside conversation")
	}
	// Quoting a targeted message must not broaden its audience, even after
	// members change or a key is moved to another conversation.
	for _, t := range targets {
		if !own && t.Ref == sender {
			continue
		}
		var ok bool
		if err := tx.QueryRow(`SELECT EXISTS(SELECT 1 FROM user_targets WHERE msg=?1 AND key_id=?2 AND ref=?3)
 OR EXISTS(SELECT 1 FROM peer_targets WHERE msg=?1 AND ref=?3)
 OR EXISTS(SELECT 1 FROM peer_delivery WHERE msg=?1 AND recipient_ref=?3)`, id, t.key, t.Ref).Scan(&ok); err != nil || !ok {
			return nil, errors.New("quote audience mismatch")
		}
	}
	if own {
		author = "user"
	} else if author == "" {
		author = channel
	}
	q.ID, q.Author = id, author
	excerpt := []rune(strings.Join(strings.Fields(body), " "))
	if len(excerpt) > 180 {
		excerpt = append(excerpt[:180], '…')
	}
	q.Text = string(excerpt)
	return &q, nil
}

func (b *Bell) compose(w http.ResponseWriter, r *http.Request, user string) {
	var input postInput
	if !decode(r, &input) || input.Source < 0 || (input.Source == 0) == (input.Group == "") ||
		input.Quote < 0 || input.Nonce == "" || len(input.Nonce) > 128 || len(input.Body) > 4096 ||
		strings.TrimSpace(input.Body) == "" || (input.Group == "" && len(input.Mentions) > 0) {
		fail(w, 400, "invalid message or destination")
		return
	}
	input.Body = strings.TrimSpace(input.Body)
	raw, _ := json.Marshal(input)
	fingerprint := hash(string(raw))
	// Keep user posts outside all key-owned idempotency namespaces.
	agent := "\x00user:" + user
	b.keysMu.RLock()
	defer b.keysMu.RUnlock()
	active := map[string]*apiKey{}
	for _, key := range b.keys {
		if key.user == user {
			active[key.ID] = key
		}
	}
	tx, err := b.db.BeginTx(r.Context(), nil)
	if err != nil {
		fail(w, 500, "cannot start post")
		return
	}
	defer tx.Rollback()
	var result Receipt
	var previous string
	err = tx.QueryRow("SELECT m.id,p.fingerprint FROM messages m JOIN user_posts p ON p.msg=m.id WHERE m.agent=? AND m.nonce=? AND p.user_id=?", agent, input.Nonce, user).Scan(&result.ID, &previous)
	if err == nil {
		if fingerprint != previous {
			fail(w, 409, "idempotency key conflict")
			return
		}
		result.Duplicate = true
		reply(w, 200, result)
		return
	}
	if err != sql.ErrNoRows {
		fail(w, 500, "cannot check post")
		return
	}
	post := postSpec{FromUser: true, PeerThread: input.Group, Send: Send{Body: input.Body, Title: "我", Priority: "normal", TTL: b.storage.ttl}}
	var targets []groupSession
	if input.Group == "" {
		session, preset, ok := directSession(tx, user, input.Source, active)
		if !ok {
			fail(w, 404, "conversation unavailable")
			return
		}
		post.Channel, post.AvatarRef, post.Avatar = session.Channel, session.Ref, preset
		targets = append(targets, session)
	} else {
		if err = tx.QueryRow("SELECT name FROM peer_groups WHERE user_id=? AND id=?", user, input.Group).Scan(&post.Channel); err != nil {
			fail(w, 404, "group unavailable")
			return
		}
		requested := map[string]bool{}
		for _, ref := range input.Mentions {
			requested[ref] = true
		}
		rows, e := tx.Query("SELECT key_id,ref,channel FROM peer_members WHERE group_id=? ORDER BY ref", input.Group)
		if e != nil {
			fail(w, 500, "cannot read members")
			return
		}
		defer rows.Close()
		for rows.Next() {
			var t groupSession
			if err = rows.Scan(&t.key, &t.Ref, &t.Channel); err != nil {
				fail(w, 500, "cannot read member")
				return
			}
			if active[t.key] == nil {
				continue
			}
			// Membership determines delivery. Mentions only flag individual
			// sessions in this snapshot, even if their display names match.
			targets = append(targets, t)
			if requested[t.Ref] {
				post.Mentions = append(post.Mentions, t.Channel)
				post.MentionRefs = append(post.MentionRefs, t.Ref)
			}
		}
		if rows.Err() != nil || rows.Close() != nil {
			fail(w, 500, "cannot read members")
			return
		}
		if len(targets) == 0 || len(post.MentionRefs) != len(input.Mentions) {
			fail(w, 409, "group membership changed")
			return
		}
	}
	if input.Quote > 0 {
		post.Quote, err = quotedPost(tx, user, input.Quote, input.Group, post.AvatarRef, targets)
		if err != nil {
			fail(w, 422, "quote unavailable for this audience")
			return
		}
	}
	stamp := now()
	spec, _ := json.Marshal(post)
	res, err := tx.Exec("INSERT INTO messages(agent,nonce,spec,created,expires,user_id,size) VALUES(?,?,?,?,?,?,?)", agent, input.Nonce, string(spec), stamp, stamp+post.TTL, user, len(spec))
	if err == nil {
		result.ID, err = res.LastInsertId()
	}
	if err == nil {
		err = b.storage.check(tx, user, result.ID, stamp)
	}
	if errors.Is(err, errFull) {
		fail(w, 429, err.Error())
		return
	}
	if err == nil {
		_, err = tx.Exec("INSERT INTO user_posts(msg,user_id,group_id,fingerprint) VALUES(?,?,?,?)", result.ID, user, input.Group, fingerprint)
	}
	for _, t := range targets {
		if err != nil {
			break
		}
		_, err = tx.Exec("INSERT INTO user_targets(msg,key_id,ref,channel) VALUES(?,?,?,?)", result.ID, t.key, t.Ref, t.Channel)
	}
	if err == nil {
		_, err = tx.Exec("INSERT INTO mail_events(msg,created) VALUES(?,?)", result.ID, stamp)
	}
	if err == nil {
		_, err = tx.Exec("INSERT INTO deliveries(msg,device,state,due) SELECT ?,id,'read',? FROM devices WHERE user_id=?", result.ID, stamp, user)
	}
	if err != nil || tx.Commit() != nil {
		fail(w, 500, "cannot save post")
		return
	}
	recipients := make([]string, 0, len(targets))
	for _, t := range targets {
		recipients = append(recipients, active[t.key].peer().ID)
	}
	b.signal(user, recipients...)
	reply(w, 201, result)
}
