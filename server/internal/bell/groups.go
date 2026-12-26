package bell

import (
	"context"
	"database/sql"
	"net/http"
	"strings"
	"unicode"
	"unicode/utf8"
)

type groupSession struct {
	Message int64  `json:"message_id"`
	Channel string `json:"channel"`
	Ref     string `json:"ref"`
	key     string
}
type peerGroup struct {
	AvatarRef string         `json:"avatar_ref"`
	ID        string         `json:"id"`
	Name      string         `json:"name"`
	Created   int64          `json:"created"`
	Members   []groupSession `json:"members"`
}

// A group has its own avatar namespace. A key editing a channel of the same
// name must never overwrite the owner's group image.
const groupAvatarOwner = "\x00group"

func (b *Bell) groups(ctx context.Context, user string) ([]peerGroup, error) {
	rows, err := b.db.QueryContext(ctx, `SELECT g.id,g.name,g.created,coalesce(m.source_msg,0),coalesce(m.channel,''),coalesce(m.ref,'')
 FROM peer_groups g LEFT JOIN peer_members m ON g.id=m.group_id
 WHERE g.user_id=? ORDER BY g.created DESC,g.id,m.channel`, user)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	groups := []peerGroup{}
	for rows.Next() {
		var g peerGroup
		var m groupSession
		if err := rows.Scan(&g.ID, &g.Name, &g.Created, &m.Message, &m.Channel, &m.Ref); err != nil {
			return nil, err
		}
		if len(groups) == 0 || groups[len(groups)-1].ID != g.ID {
			g.AvatarRef = avatarRef(groupAvatarOwner, g.ID)
			g.Members = []groupSession{}
			groups = append(groups, g)
		}
		if m.Message != 0 {
			current := &groups[len(groups)-1]
			current.Members = append(current.Members, m)
		}
	}
	return groups, rows.Err()
}

func (b *Bell) listGroups(w http.ResponseWriter, r *http.Request, user string) {
	groups, err := b.groups(r.Context(), user)
	if err != nil {
		fail(w, 500, "cannot read groups")
		return
	}
	reply(w, 200, groups)
}

// Resolve the selected conversation from a message delivered to this account.
// Existing memberships remain editable after their source messages expire.
func resolveSession(tx *sql.Tx, user, id string, mid int64, active map[string]*apiKey) (groupSession, bool) {
	m, _, ok := directSession(tx, user, mid, active)
	m.Message = mid
	if ok {
		return m, true
	}
	if id != "" {
		err := tx.QueryRow(`SELECT p.key_id,p.channel,p.ref FROM peer_members p JOIN peer_groups g ON g.id=p.group_id
 WHERE p.source_msg=? AND p.group_id=? AND g.user_id=?`, mid, id, user).Scan(&m.key, &m.Channel, &m.Ref)
		return m, err == nil && active[m.key] != nil
	}
	return m, false
}

// Only paired devices may change memberships. A channel label alone cannot
// identify a sender. Resolve the key on the server, never trust a supplied name.
func (b *Bell) changeGroup(w http.ResponseWriter, r *http.Request, user string) {
	var input struct {
		Name     string  `json:"name"`
		Messages []int64 `json:"message_ids"`
		Avatar   string  `json:"avatar"`
		Image    string  `json:"image_base64"`
	}
	var picture string
	id := r.PathValue("id")
	if r.Method != http.MethodDelete {
		if !decode(r, &input) {
			fail(w, 400, "invalid group")
			return
		}
		input.Name = strings.TrimSpace(input.Name)
		if input.Name == "" || len(input.Name) > 96 || utf8.RuneCountInString(input.Name) > 64 || strings.IndexFunc(input.Name, unicode.IsControl) >= 0 || len(input.Messages) < 2 {
			fail(w, 400, "invalid group name or membership")
			return
		}
		if input.Avatar != "" || input.Image != "" {
			var err error
			picture, err = avatarValue(input.Avatar, input.Image)
			if err != nil {
				fail(w, 422, "invalid group avatar")
				return
			}
		}
	}
	b.keysMu.Lock()
	defer b.keysMu.Unlock()
	active := map[string]*apiKey{}
	for _, key := range b.keys {
		if key.user == user {
			active[key.ID] = key
		}
	}
	tx, err := b.db.BeginTx(r.Context(), nil)
	if err != nil {
		fail(w, 500, "cannot change group")
		return
	}
	defer tx.Rollback()
	group := peerGroup{ID: id, Name: input.Name, Created: now()}
	if id != "" {
		if tx.QueryRow("SELECT created FROM peer_groups WHERE id=? AND user_id=?", id, user).Scan(&group.Created) != nil {
			fail(w, 404, "unknown group")
			return
		}
	}
	if r.Method == http.MethodPost {
		var count int
		if err = tx.QueryRow("SELECT count(*) FROM peer_groups WHERE user_id=?", user).Scan(&count); err != nil {
			fail(w, 500, "cannot change group")
			return
		}
		if count >= maxGroups {
			fail(w, 409, "group limit reached")
			return
		}
	}
	seen := map[string]bool{}
	for _, mid := range input.Messages {
		m, ok := resolveSession(tx, user, id, mid, active)
		if !ok || seen[m.key] {
			fail(w, 400, "choose active sessions from distinct keys")
			return
		}
		seen[m.key] = true
		group.Members = append(group.Members, m)
	}
	switch r.Method {
	case http.MethodPost:
		group.ID = random(16)
		_, err = tx.Exec("INSERT INTO peer_groups(id,user_id,name,created) VALUES(?,?,?,?)", group.ID, user, group.Name, group.Created)
	case http.MethodPut:
		_, err = tx.Exec("UPDATE peer_groups SET name=? WHERE user_id=? AND id=?", group.Name, user, id)
		if err == nil {
			_, err = tx.Exec("DELETE FROM peer_members WHERE group_id=?", id)
		}
	case http.MethodDelete:
		_, err = tx.Exec("DELETE FROM peer_groups WHERE user_id=? AND id=?", user, id)
		if err == nil {
			_, err = tx.Exec("DELETE FROM conversation_avatars WHERE user_id=? AND agent=? AND channel=?", user, groupAvatarOwner, id)
		}
	}
	group.AvatarRef = avatarRef(groupAvatarOwner, group.ID)
	if err == nil && picture != "" {
		if _, err = writeAvatar(tx, user, groupAvatarOwner, group.ID, picture); err != nil {
			fail(w, 422, "cannot save group avatar")
			return
		}
	}
	for _, m := range group.Members {
		if err != nil {
			break
		}
		_, err = tx.Exec("INSERT INTO peer_members(group_id,key_id,source_msg,channel,ref) VALUES(?,?,?,?,?)", group.ID, m.key, m.Message, m.Channel, m.Ref)
	}
	if err != nil || tx.Commit() != nil {
		fail(w, 500, "cannot change group")
		return
	}
	b.wakeReaders(user)
	b.signal(user, "")
	if r.Method == http.MethodDelete {
		w.WriteHeader(204)
		return
	}
	status := 200
	if r.Method == http.MethodPost {
		status = 201
	}
	reply(w, status, group)
}

// A destination identifies one direct edge in one group. Replacing either
// session invalidates old addresses even if the new session uses the same key.
func (b *Bell) visiblePeers(ctx context.Context, key *apiKey) (map[string]*peerRoute, error) {
	rows, err := b.db.QueryContext(ctx, `SELECT g.id,g.name,mine.channel,other.key_id,other.channel
 FROM peer_members mine JOIN peer_groups g ON mine.group_id=g.id
 JOIN peer_members other ON g.id=other.group_id
 WHERE g.user_id=? AND mine.key_id=? AND other.key_id<>mine.key_id`, key.user, key.ID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	active := map[string]*apiKey{}
	for _, k := range b.keys {
		if k.user == key.user {
			active[k.ID] = k
		}
	}
	out := map[string]*peerRoute{}
	for rows.Next() {
		var group, name, mine, id, theirs string
		if err := rows.Scan(&group, &name, &mine, &id, &theirs); err != nil {
			return nil, err
		}
		other := active[id]
		if other == nil {
			continue
		}
		a, bref := avatarRef(key.owner, mine), avatarRef(other.owner, theirs)
		from := peer{ID: hash(group + a + bref)[:32], Name: mine, Group: name, GroupID: group}
		to := peer{ID: hash(group + bref + a)[:32], Name: theirs, Group: name, GroupID: group}
		out[to.ID] = &peerRoute{from: from, to: to, receiver: other.peer().ID, recipientAgent: other.owner}
	}
	return out, rows.Err()
}

func (b *Bell) wakeReaders(user string) {
	b.mu.Lock()
	defer b.mu.Unlock()
	for ch, s := range b.sockets {
		if s.user == user && s.peer != "" {
			select {
			case ch <- struct{}{}:
			default:
			}
		}
	}
}
