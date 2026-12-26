package bell

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/base64"
	"errors"
	"image"
	"image/color"
	"image/png"
	"slices"
	"strings"
)

type avatarInput struct {
	Channel string `json:"channel" jsonschema:"Exact conversation channel, or general for the default inbox."`
	Avatar  string `json:"avatar,omitempty" jsonschema:"A built-in preset, or initial to restore the channel initial. Excludes image_base64."`
	Image   string `json:"image_base64,omitempty" jsonschema:"Authorized static PNG or JPEG as standard base64, up to 128 KiB decoded. No prefix, URL or path. Excludes avatar."`
}

type avatarResult struct {
	Channel string `json:"channel"`
	Updated bool   `json:"updated"`
}

func avatarRef(agent, channel string) string {
	return hash(agent + "\x00" + channel)
}

// Keep only a square thumbnail. Averaging premultiplied pixels preserves
// transparent edges and re-encoding drops metadata from the uploaded file.
func thumbnail(encoded string) (string, error) {
	src, err := decodeRaster(encoded, "")
	if err != nil {
		return "", err
	}
	b := src.Bounds()
	side := min(b.Dx(), b.Dy())
	n := min(side, 128)
	origin := b.Min.Add(image.Pt((b.Dx()-side)/2, (b.Dy()-side)/2))
	dst := image.NewRGBA(image.Rect(0, 0, n, n))
	for y := range n {
		for x := range n {
			var r, g, bl, a, count uint32
			for j := y * side / n; j < (y+1)*side/n; j++ {
				for i := x * side / n; i < (x+1)*side/n; i++ {
					rr, gg, bb, aa := src.At(origin.X+i, origin.Y+j).RGBA()
					r, g, bl, a = r+rr, g+gg, bl+bb, a+aa
					count++
				}
			}
			div := count * 257
			dst.SetRGBA(x, y, color.RGBA{R: uint8(r / div), G: uint8(g / div), B: uint8(bl / div), A: uint8(a / div)})
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, dst); err != nil {
		return "", err
	}
	return "png:" + base64.StdEncoding.EncodeToString(buf.Bytes()), nil
}

func (b *Bell) setAvatar(user, agent string, in avatarInput) (avatarResult, error) {
	channel := strings.TrimSpace(in.Channel)
	var out avatarResult
	if channel == "" || len(channel) > 96 {
		return out, errors.New("invalid channel")
	}
	value, err := avatarValue(in.Avatar, in.Image)
	if err != nil {
		return out, err
	}

	// Bound the image cache shared by all devices on an account. Replacing
	// an existing image or reverting to a preset always remains possible.
	tx, err := b.db.Begin()
	if err != nil {
		return out, err
	}
	defer tx.Rollback()
	n, err := writeAvatar(tx, user, agent, channel, value)
	if err != nil {
		return out, err
	}
	if err := tx.Commit(); err != nil {
		return out, err
	}
	if n > 0 {
		b.signal(user, "")
	}
	return avatarResult{Channel: channel, Updated: n > 0}, nil
}

func avatarValue(preset, encoded string) (string, error) {
	if (preset == "") == (encoded == "") {
		return "", errors.New("specify exactly one of avatar or image_base64")
	}
	if encoded != "" {
		return thumbnail(encoded)
	}
	if !slices.Contains(avatarNames, preset) {
		return "", errors.New("invalid avatar preset")
	}
	return preset, nil
}

func writeAvatar(tx *sql.Tx, user, agent, channel, value string) (int64, error) {
	var count int
	if err := tx.QueryRow("SELECT COUNT(*) FROM conversation_avatars WHERE user_id=? AND NOT (agent=? AND channel=?)", user, agent, channel).Scan(&count); err != nil {
		return 0, err
	}
	if count >= maxAvatars {
		return 0, errors.New("account limit of conversation avatars reached")
	}
	if strings.HasPrefix(value, "png:") {
		err := tx.QueryRow(`SELECT COUNT(*) FROM conversation_avatars
 WHERE user_id=? AND avatar LIKE 'png:%' AND NOT (agent=? AND channel=?)`, user, agent, channel).Scan(&count)
		if err != nil {
			return 0, err
		}
		if count >= 64 {
			return 0, errors.New("account limit of 64 custom images reached, switch an existing avatar to a preset first")
		}
	}
	// REPLACE allocates a fresh cursor without keeping old images.
	// An identical retry does not trigger a sync or advance that cursor.
	res, err := tx.Exec(`INSERT OR REPLACE INTO conversation_avatars(user_id,agent,channel,avatar)
 SELECT ?1,?2,?3,?4 WHERE NOT EXISTS (
 SELECT 1 FROM conversation_avatars WHERE user_id=?1 AND agent=?2 AND channel=?3 AND avatar=?4)`,
		user, agent, channel, value)
	if err != nil {
		return 0, err
	}
	return res.RowsAffected()
}

type avatarChange struct {
	Revision int64  `json:"revision"`
	Ref      string `json:"ref"`
	Avatar   string `json:"avatar"`
}

type inboxPage struct {
	PeerReceived []int64          `json:"peer_received_ids,omitempty"`
	Groups       []peerGroup      `json:"groups"`
	Messages     []Message        `json:"messages"`
	Avatars      []avatarChange   `json:"avatars"`
	Refs         map[int64]string `json:"refs,omitempty"`
	More         bool             `json:"more_avatars,omitempty"`
}

const avatarPageSize = 16

func (b *Bell) avatarChanges(device string, revision int64) ([]avatarChange, error) {
	rows, err := b.db.Query(`SELECT a.revision,a.agent,a.channel,a.avatar
 FROM conversation_avatars a JOIN devices d ON d.user_id=a.user_id
 WHERE d.id=? AND a.revision>? ORDER BY a.revision LIMIT ?`, device, revision, avatarPageSize+1)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	changes := []avatarChange{}
	for rows.Next() {
		var c avatarChange
		var agent, channel string
		if err := rows.Scan(&c.Revision, &agent, &channel, &c.Avatar); err != nil {
			return nil, err
		}
		c.Ref = avatarRef(agent, channel)
		changes = append(changes, c)
	}
	return changes, rows.Err()
}

func (b *Bell) avatarPage(device string, after, revision int64, messages []Message) (inboxPage, error) {
	changes, err := b.avatarChanges(device, revision)
	page := inboxPage{Messages: messages, Avatars: changes}
	if err == nil {
		var user string
		if err = b.db.QueryRow("SELECT user_id FROM devices WHERE id=?", device).Scan(&user); err == nil {
			page.Groups, err = b.groups(context.Background(), user)
		}
	}
	if err != nil {
		return page, err
	}
	if len(changes) > avatarPageSize {
		page.More = true
		page.Avatars = changes[:avatarPageSize]
	}
	if after == 0 || revision != 0 || len(page.Avatars) == 0 {
		return page, nil
	}
	// Backfill only the on-device history window on the first avatar sync
	// after an upgrade. Never resend message bodies or expose key IDs.
	history, err := b.db.Query(`SELECT m.id,m.agent,COALESCE(p.sender_name,json_extract(m.spec,'$.channel'))
 FROM deliveries d JOIN messages m ON m.id=d.msg
 LEFT JOIN peer_messages p ON p.msg=m.id
 WHERE d.device=? AND m.id<=? AND m.expires>? AND d.state!='superseded'
 ORDER BY m.id DESC LIMIT 300`, device, after, now())
	if err != nil {
		return page, err
	}
	defer history.Close()
	page.Refs = make(map[int64]string)
	for history.Next() {
		var id int64
		var agent, channel string
		if err := history.Scan(&id, &agent, &channel); err != nil {
			return page, err
		}
		page.Refs[id] = avatarRef(agent, channel)
	}
	return page, history.Err()
}
