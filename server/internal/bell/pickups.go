package bell

import (
	"net/http"
	"strconv"
)

type pickup struct {
	Channel string `json:"channel"`
	Ref     string `json:"ref"`
}

type pickupList struct {
	Received []pickup `json:"received"`
	Complete bool     `json:"complete"`
}

// Only a phone that was delivered this message can inspect its recipients.
// Read the original targets in one snapshot, even if the group has changed.
func (b *Bell) groupPickups(w http.ResponseWriter, r *http.Request, device string) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		fail(w, 400, "invalid message ID")
		return
	}
	rows, err := b.db.QueryContext(r.Context(), `WITH delivered AS (
 SELECT m.id,m.user_id FROM messages m JOIN deliveries d ON d.msg=m.id
 JOIN devices v ON v.id=d.device AND v.user_id=m.user_id
 WHERE m.id=? AND d.device=? AND d.state!='superseded' AND m.expires>?
 )
 SELECT t.channel,t.ref,t.received FROM delivered d
 JOIN user_posts p ON p.msg=d.id AND p.user_id=d.user_id AND p.group_id<>''
 JOIN user_targets t ON t.msg=p.msg
 UNION ALL
 SELECT t.channel,t.ref,t.received FROM delivered d
 JOIN peer_messages p ON p.msg=d.id AND p.user_id=d.user_id AND p.group_id<>''
 JOIN peer_targets t ON t.msg=p.msg
 UNION ALL
 SELECT p.recipient_name,t.recipient_ref,t.received FROM delivered d
 JOIN peer_messages p ON p.msg=d.id AND p.user_id=d.user_id AND p.group_id<>'' AND p.recipient_name<>''
 JOIN peer_delivery t ON t.msg=p.msg
 ORDER BY 1,2`, id, device, now())
	if err != nil {
		fail(w, 500, "cannot read pickups")
		return
	}
	defer rows.Close()
	out := pickupList{Received: []pickup{}, Complete: true}
	found := false
	for rows.Next() {
		var member pickup
		var received bool
		if err := rows.Scan(&member.Channel, &member.Ref, &received); err != nil {
			fail(w, 500, "cannot read pickups")
			return
		}
		found = true
		if received {
			out.Received = append(out.Received, member)
		} else {
			out.Complete = false
		}
	}
	if rows.Err() != nil {
		fail(w, 500, "cannot read pickups")
		return
	}
	if !found {
		fail(w, 404, "message unavailable")
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	reply(w, 200, out)
}
