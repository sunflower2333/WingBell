package bell

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/coder/websocket"
	"github.com/google/jsonschema-go/jsonschema"
	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/sunflower2333/WingBell/server/internal/update"
	"golang.org/x/time/rate"
)

type Bell struct {
	storage             storagePolicy
	Updates             *update.Manager
	db                  *sql.DB
	legacyDeviceColumns bool
	adminDigest         string
	inviteKey           []byte
	PublicURL           string
	keysMu              sync.RWMutex
	keys                map[string]*apiKey
	providers           map[string]Provider
	pairing             *rate.Limiter
	accounts            map[string]*rate.Limiter // Guarded by keysMu.
	mu                  sync.Mutex
	phones              map[string]*rate.Limiter
	sockets             map[chan struct{}]subscription
}

func New(db *sql.DB, agents map[string]string, providers map[string]Provider) (*Bell, error) {
	return NewWithAdmin(db, agents, providers, "")
}

func NewWithAdmin(db *sql.DB, agents map[string]string, providers map[string]Provider, adminToken string) (*Bell, error) {
	b := &Bell{db: db, keys: make(map[string]*apiKey), pairing: rate.NewLimiter(2, 12), providers: providers, sockets: map[chan struct{}]subscription{},
		accounts: map[string]*rate.Limiter{}, phones: map[string]*rate.Limiter{}}
	b.storage = defaultStorage()
	if err := db.QueryRow("SELECT EXISTS(SELECT 1 FROM pragma_table_info('devices') WHERE name='platform')").Scan(&b.legacyDeviceColumns); err != nil {
		return nil, err
	}
	if err := b.loadKeys(agents); err != nil {
		return nil, err
	}
	if err := b.configureAdmin(adminToken); err != nil {
		return nil, err
	}
	return b, nil
}

type subscription struct{ user, device, peer string }

// Phones sync on all account changes. A waiting agent only needs its own mail.
func (b *Bell) signal(user string, recipients ...string) {
	b.mu.Lock()
	defer b.mu.Unlock()
	for ch, s := range b.sockets {
		if s.user == user && (s.peer == "" || slices.Contains(recipients, s.peer)) {
			select {
			case ch <- struct{}{}:
			default:
			}
		}
	}
}
func (b *Bell) live(w http.ResponseWriter, r *http.Request, id string) {
	conn, err := websocket.Accept(w, r, nil)
	if err != nil {
		return
	}
	defer conn.CloseNow()
	ctx := conn.CloseRead(r.Context())
	ch := make(chan struct{}, 1)
	b.mu.Lock()
	var user string
	if b.db.QueryRow("SELECT user_id FROM devices WHERE id=?", id).Scan(&user) != nil {
		b.mu.Unlock()
		return
	}
	open := 0
	for _, s := range b.sockets {
		if s.device == id {
			open++
		}
	}
	if open >= maxLive {
		b.mu.Unlock()
		conn.Close(websocket.StatusTryAgainLater, "too many live connections")
		return
	}
	b.sockets[ch] = subscription{user: user, device: id}
	ch <- struct{}{}
	b.mu.Unlock()
	defer func() { b.mu.Lock(); delete(b.sockets, ch); b.mu.Unlock() }()
	timer := time.NewTicker(25 * time.Second)
	defer timer.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-timer.C:
			var alive int
			if b.db.QueryRow("SELECT 1 FROM devices WHERE id=?", id).Scan(&alive) != nil {
				return
			}
			c, cancel := context.WithTimeout(ctx, 8*time.Second)
			err = conn.Ping(c)
			cancel()
		case _, ok := <-ch:
			if !ok {
				return
			}
			c, cancel := context.WithTimeout(ctx, 6*time.Second)
			err = conn.Write(c, websocket.MessageText, []byte(`{"type":"sync"}`))
			cancel()
		}
		if err != nil {
			return
		}
	}
}
func reply(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}
func fail(w http.ResponseWriter, status int, reason string) {
	reply(w, status, map[string]string{"error": reason})
}
func decode(r *http.Request, v any) bool {
	d := json.NewDecoder(r.Body)
	d.DisallowUnknownFields()
	return d.Decode(v) == nil && d.Decode(new(any)) == io.EOF
}
func bearer(r *http.Request) string {
	s, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	if !ok {
		return ""
	}
	return s
}

type authenticated func(http.ResponseWriter, *http.Request, string)

func (b *Bell) device(f authenticated) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var id string
		if b.db.QueryRow("SELECT d.id FROM devices d JOIN users u ON u.id=d.user_id WHERE d.hash=?", hash(bearer(r))).Scan(&id) != nil {
			fail(w, 401, "device authorization required")
			return
		}
		if !b.allowPhone(id) {
			fail(w, 429, "rate limited")
			return
		}
		f(w, r, id)
	}
}
func (b *Bell) authorized(f func(http.ResponseWriter, *http.Request, *apiKey)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		digest := hash(bearer(r))
		b.keysMu.RLock()
		key := b.keys[digest]
		b.keysMu.RUnlock()
		if key == nil {
			fail(w, 401, "agent authorization required")
			return
		}
		if !key.limit.Allow() || !key.account.Allow() {
			fail(w, 429, "rate limited")
			return
		}
		f(w, r, key)
	}
}

type tokenSet struct {
	Huawei string `json:"huawei,omitempty"`
	Honor  string `json:"honor,omitempty"`
	Vivo   string `json:"vivo,omitempty"`
	Xiaomi string `json:"xiaomi,omitempty"`
	Oppo   string `json:"oppo,omitempty"`
	FCM    string `json:"fcm,omitempty"`
}
type registration struct {
	Tokens  tokenSet `json:"tokens"`
	Private bool     `json:"private"`
}

// A mobile installation can keep its provider tokens when paired again.
// Detach its old registration before activating the new device, including
// fallback providers that could still carry the previous user's messages.
func (b *Bell) registerDevice(ctx context.Context, id, tokens string, private bool) error {
	tx, err := b.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	res, err := tx.ExecContext(ctx, "UPDATE devices SET tokens=?,private=? WHERE id=?", tokens, private, id)
	if err != nil {
		return err
	}
	if n, err := res.RowsAffected(); err != nil || n != 1 {
		return sql.ErrNoRows
	}
	if tokens != "{}" {
		_, err = tx.ExecContext(ctx, `UPDATE devices SET tokens='{}',private=1
 WHERE id<>? AND tokens<>'{}' AND EXISTS (
 SELECT 1 FROM json_each(devices.tokens) AS old JOIN json_each(?) AS fresh
 ON old.key=fresh.key AND old.value=fresh.value)`, id, tokens)
		if err != nil {
			return err
		}
	}
	return tx.Commit()
}

func (b *Bell) Handler() http.Handler {
	mux := http.NewServeMux()
	if b.Updates != nil {
		mux.HandleFunc("GET /v1/admin/update", b.admin(b.Updates.ServeHTTP))
		mux.HandleFunc("POST /v1/admin/update", b.admin(b.Updates.ServeHTTP))
	}
	mux.HandleFunc("GET /v1/admin/users", b.admin(b.listUsers))
	mux.HandleFunc("POST /v1/admin/users", b.admin(b.createUser))
	mux.HandleFunc("DELETE /v1/admin/users/{user}", b.admin(b.deleteUser))
	mux.HandleFunc("GET /v1/admin/users/{user}/codes", b.admin(b.userCodes))
	mux.HandleFunc("POST /v1/admin/users/{user}/codes", b.admin(b.userCodes))
	mux.HandleFunc("DELETE /v1/admin/users/{user}/codes/{id}", b.admin(b.revokeUserCode))
	mux.HandleFunc("GET /v1/admin/users/{user}/devices", b.admin(b.userDevices))
	mux.HandleFunc("DELETE /v1/admin/users/{user}/devices/{device}", b.admin(b.userDevices))
	mux.HandleFunc("POST /v1/admin/users/{user}/devices/{device}/replacement-code", b.admin(b.userCodes))
	mux.HandleFunc("GET /v1/me/devices", b.device(b.myDevices))
	mux.HandleFunc("DELETE /v1/me/devices/{device}", b.device(b.myDevices))
	mux.HandleFunc("GET /v1/keys", b.member(b.listKeys))
	mux.HandleFunc("POST /v1/keys", b.device(b.createKey))
	mux.HandleFunc("DELETE /v1/keys/{id}", b.member(b.revokeKey))
	mux.HandleFunc("GET /v1/peer-groups", b.member(b.listGroups))
	mux.HandleFunc("POST /v1/compose", b.member(b.compose))
	mux.HandleFunc("POST /v1/peer-groups", b.member(b.changeGroup))
	mux.HandleFunc("PUT /v1/peer-groups/{id}", b.member(b.changeGroup))
	mux.HandleFunc("DELETE /v1/peer-groups/{id}", b.member(b.changeGroup))
	// Old apps used administrator-only paths. Keep the same role check and owner filter.
	mux.HandleFunc("GET /v1/admin/codes", b.admin(b.listCodes))
	mux.HandleFunc("POST /v1/admin/codes", b.admin(b.createCode))
	mux.HandleFunc("DELETE /v1/admin/codes/{id}", b.admin(b.revokeCode))
	mux.HandleFunc("GET /v1/admin/keys", b.admin(b.member(b.listKeys)))
	mux.HandleFunc("POST /v1/admin/keys", b.admin(b.device(b.createKey)))
	mux.HandleFunc("DELETE /v1/admin/keys/{id}", b.admin(b.member(b.revokeKey)))
	mux.HandleFunc("GET /health", func(w http.ResponseWriter, r *http.Request) { reply(w, 200, map[string]bool{"ok": true}) })
	mux.HandleFunc("POST /v1/pair", func(w http.ResponseWriter, r *http.Request) {
		var p Pair
		if !decode(r, &p) {
			fail(w, 400, "invalid request")
			return
		}
		v, e := b.pair(p)
		if e != nil {
			// Count only failures, so junk requests cannot block a valid code.
			if !b.pairing.Allow() {
				fail(w, 429, "rate limited")
				return
			}
			fail(w, 403, "invalid or expired pairing")
			return
		}
		reply(w, 201, v)
	})
	mux.HandleFunc("GET /v1/live", b.device(b.live))
	mux.HandleFunc("DELETE /v1/device", b.device(func(w http.ResponseWriter, r *http.Request, id string) {
		if Revoke(b.db, id) != nil {
			fail(w, 500, "unable to remove device")
			return
		}
		b.disconnect(id)
		w.WriteHeader(204)
	}))
	mux.HandleFunc("PUT /v1/device", b.device(func(w http.ResponseWriter, r *http.Request, id string) {
		cfg := registration{Private: true}
		if !decode(r, &cfg) {
			fail(w, 400, "invalid registration")
			return
		}
		raw, _ := json.Marshal(cfg.Tokens)
		if len(raw) > 8192 {
			fail(w, 400, "invalid tokens")
			return
		}
		if err := b.registerDevice(r.Context(), id, string(raw), cfg.Private); err != nil {
			fail(w, 500, "update failed")
			return
		}
		available := []string{}
		for _, p := range routes(cfg.Tokens) {
			if b.providers[p.name] != nil {
				available = append(available, p.name)
			}
		}
		reply(w, 200, map[string]any{"routes": available, "admin": b.isAdmin(id)})
	}))
	mux.HandleFunc("GET /v1/messages", b.device(func(w http.ResponseWriter, r *http.Request, id string) {
		query := r.URL.Query()
		raw := query.Get("after")
		if raw == "" {
			raw = "0"
		}
		n, e := strconv.ParseInt(raw, 10, 64)
		if e != nil || n < 0 {
			fail(w, 400, "invalid cursor")
			return
		}
		withAvatars := query.Has("avatar_after")
		var revision int64
		if withAvatars {
			revision, e = strconv.ParseInt(query.Get("avatar_after"), 10, 64)
			if e != nil || revision < 0 {
				fail(w, 400, "invalid avatar cursor")
				return
			}
		}
		v, e := b.inbox(id, n)
		if e != nil {
			fail(w, 500, "cannot sync")
			return
		}
		if withAvatars {
			page, err := b.avatarPage(id, n, revision, v)
			if err != nil {
				fail(w, 500, "cannot sync avatars")
				return
			}
			if rawIDs := query.Get("peer_pending"); rawIDs != "" {
				// Clients rotate through outstanding IDs in bounded batches.
				if len(rawIDs) > 6000 || strings.Count(rawIDs, ",") >= 300 {
					fail(w, 400, "invalid pending IDs")
					return
				}
				var ids []int64
				for raw := range strings.SplitSeq(rawIDs, ",") {
					msg, parseErr := strconv.ParseInt(raw, 10, 64)
					if parseErr != nil || msg < 1 {
						fail(w, 400, "invalid pending IDs")
						return
					}
					ids = append(ids, msg)
				}
				page.PeerReceived, err = b.peerReceipts(r.Context(), id, ids)
				if err != nil {
					fail(w, 500, "cannot sync receipts")
					return
				}
			}
			reply(w, 200, page)
			return
		}
		for i := range v {
			v[i].AvatarRef = ""
		}
		reply(w, 200, v)
	}))
	mux.HandleFunc("POST /v1/reply", b.device(func(w http.ResponseWriter, r *http.Request, id string) {
		var answer struct {
			ID   int64  `json:"id"`
			Text string `json:"text"`
		}
		if !decode(r, &answer) || answer.ID < 1 || strings.TrimSpace(answer.Text) == "" || len(answer.Text) > 4096 {
			fail(w, 400, "invalid reply")
			return
		}
		ok, err := b.answer(id, answer.ID, strings.TrimSpace(answer.Text))
		if err != nil {
			fail(w, 500, "reply failed")
		} else if !ok {
			fail(w, 409, "question unavailable or already answered")
		} else {
			w.WriteHeader(204)
		}
	}))
	mux.HandleFunc("POST /v1/ack", b.device(func(w http.ResponseWriter, r *http.Request, id string) {
		var a struct {
			IDs   []int64 `json:"ids"`
			State string  `json:"state"`
		}
		if !decode(r, &a) || len(a.IDs) == 0 || len(a.IDs) > 100 || (a.State != "received" && a.State != "read") {
			fail(w, 400, "invalid receipt")
			return
		}
		tx, e := b.db.Begin()
		if e != nil {
			fail(w, 500, "receipt failed")
			return
		}
		defer tx.Rollback()
		for _, msg := range a.IDs {
			_, e = tx.Exec("UPDATE deliveries SET state=?,route=CASE WHEN route='' THEN 'sync' ELSE route END WHERE device=? AND msg=? AND state NOT IN ('read','superseded')", a.State, id, msg)
			if e != nil {
				fail(w, 500, "receipt failed")
				return
			}
		}
		if tx.Commit() != nil {
			fail(w, 500, "receipt failed")
			return
		}
		w.WriteHeader(204)
	}))
	mux.HandleFunc("POST /v1/messages", b.authorized(func(w http.ResponseWriter, r *http.Request, key *apiKey) {
		var s sendInput
		if !decode(r, &s) {
			fail(w, 400, "invalid payload")
			return
		}
		out, e := b.sendTo(r.Context(), key, hash(bearer(r)), s)
		if errors.Is(e, errFull) {
			fail(w, 429, e.Error())
			return
		}
		if e != nil {
			fail(w, 400, "invalid message, unavailable inbox or conflicting key")
			return
		}
		reply(w, 202, out)
	}))
	mux.HandleFunc("GET /v1/messages/{id}/pickups", b.device(b.groupPickups))
	mux.HandleFunc("GET /v1/messages/{id}", b.authorized(func(w http.ResponseWriter, r *http.Request, key *apiKey) {
		n, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
		v, e := b.statusFor(r.Context(), key, n)
		if e != nil {
			fail(w, 404, "unknown message")
			return
		}
		reply(w, 200, v)
	}))
	mux.HandleFunc("/mcp", b.authorized(func(w http.ResponseWriter, r *http.Request, key *apiKey) { key.handler.ServeHTTP(w, r) }))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		// Native clients have no browser origin. Do not expose credentials to arbitrary websites.
		if r.Header.Get("Origin") != "" && r.Header.Get("Origin") != "https://"+r.Host {
			fail(w, 403, "invalid origin")
			return
		}
		limit := int64(65536)
		if (r.Method == http.MethodPost && (r.URL.Path == "/mcp" || r.URL.Path == "/v1/messages")) ||
			((r.Method == http.MethodPost || r.Method == http.MethodPut) && strings.HasPrefix(r.URL.Path, "/v1/peer-groups")) {
			limit += 4 * ((maxImageBytes + 2) / 3)
		}
		r.Body = http.MaxBytesReader(w, r.Body, limit)
		mux.ServeHTTP(w, r)
	})
}

type target struct {
	ID int64 `json:"id"`
}

func avatarInputSchema[T any]() *jsonschema.Schema {
	schema, err := jsonschema.For[T](nil)
	if err != nil {
		panic(err)
	}
	field := schema.Properties["avatar"]
	for _, name := range avatarNames {
		field.Enum = append(field.Enum, name)
	}
	return schema
}

func (b *Bell) mcpHandler(key *apiKey, digest string) http.Handler {
	user, agent := key.user, key.owner
	server := mcp.NewServer(&mcp.Implementation{Name: "wingbell", Version: strings.TrimPrefix(update.Version, "v")}, &mcp.ServerOptions{Instructions: mcpInstructions})
	b.addPeerTools(server, key, digest)
	mcp.AddTool(server, &mcp.Tool{Name: "set_avatar", InputSchema: avatarInputSchema[avatarInput](), Description: "Set a persistent conversation avatar for this key and channel without sending a message. Supply exactly one of avatar or image_base64. Overrides send_message presets. Only upload authorized artwork."}, func(ctx context.Context, req *mcp.CallToolRequest, in avatarInput) (*mcp.CallToolResult, avatarResult, error) {
		v, e := b.setAvatar(user, agent, in)
		return nil, v, e
	})
	mcp.AddTool(server, &mcp.Tool{Name: "send_message", InputSchema: avatarInputSchema[sendInput](), Description: "Send to the user (default), one visible peer via to, or a whole group via group_id. Use list_peers for IDs. Optional mentions flag group members without limiting visibility. The owner sees each message. Follow notice in the result, it reports unread messages from the owner. Never send credentials or automatically echo messages."}, func(ctx context.Context, req *mcp.CallToolRequest, in sendInput) (*mcp.CallToolResult, Receipt, error) {
		v, e := b.sendTo(ctx, key, digest, in)
		return nil, v, e
	})
	mcp.AddTool(server, &mcp.Tool{Name: "get_delivery_status", Description: "Optionally check one inbox receipt and replies by message ID. Received means at least one client synced. Read means opened or answered. Replies come from the account owner. Follow notice in the result, it reports unread messages from the owner."}, func(ctx context.Context, req *mcp.CallToolRequest, in target) (*mcp.CallToolResult, DeliveryStatus, error) {
		v, e := b.statusFor(ctx, key, in.ID)
		return nil, v, e
	})
	return mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return server }, &mcp.StreamableHTTPOptions{Stateless: true, JSONResponse: true})
}
