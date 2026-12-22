package bell

import (
	"bytes"
	"context"
	"crypto/md5" // Required by the vivo server authentication protocol.
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"

	"golang.org/x/oauth2"
	"golang.org/x/oauth2/google"
)

type object = map[string]any

var client = &http.Client{Timeout: 12 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}

func post(ctx context.Context, endpoint string, headers map[string]string, body any) (object, Result) {
	mime := "application/json"
	var data []byte
	if form, ok := body.(url.Values); ok {
		data = []byte(form.Encode())
		mime = "application/x-www-form-urlencoded"
	} else {
		data, _ = json.Marshal(body)
	}
	req, err := http.NewRequestWithContext(ctx, "POST", endpoint, bytes.NewReader(data))
	if err != nil {
		return nil, Rejected
	}
	req.Header.Set("Content-Type", mime)
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := client.Do(req)
	if err != nil {
		return nil, Uncertain
	}
	defer resp.Body.Close()
	if resp.StatusCode == 429 || resp.StatusCode == 503 {
		return nil, Retry
	}
	if resp.StatusCode >= 500 {
		return nil, Uncertain
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, Rejected
	}
	var v object
	dec := json.NewDecoder(io.LimitReader(resp.Body, 65536))
	dec.UseNumber()
	if dec.Decode(&v) != nil {
		return nil, Uncertain
	}
	return v, Accepted
}
func code(ctx context.Context, endpoint string, h map[string]string, body any, want string) Result {
	x, r := post(ctx, endpoint, h, body)
	return vendorResult(x, r, "code", want)
}

func vendorResult(x object, r Result, field, want string) Result {
	if r == Accepted {
		if x[field] == nil {
			return Uncertain
		}
		if fmt.Sprint(x[field]) != want {
			return Rejected
		}
	}
	return r
}
func shorten(s string, n int) string {
	chars := []rune(strings.Join(strings.Fields(s), " "))
	if len(chars) > n {
		return string(chars[:n-1]) + "…"
	}
	return string(chars)
}
func number(i int64) string { return strconv.FormatInt(i, 10) }
func fcm(raw []byte) (Provider, error) {
	var sa struct {
		Project string `json:"project_id"`
	}
	cfg, e := google.JWTConfigFromJSON(raw, "https://www.googleapis.com/auth/firebase.messaging")
	if e != nil || json.Unmarshal(raw, &sa) != nil || sa.Project == "" {
		return nil, errors.New("invalid Firebase service account")
	}
	cfg.TokenURL = "https://oauth2.googleapis.com/token"
	src := cfg.TokenSource(context.WithValue(context.Background(), oauth2.HTTPClient, client))
	endpoint := "https://fcm.googleapis.com/v1/projects/" + url.PathEscape(sa.Project) + "/messages:send"
	return firebaseSender(src, endpoint), nil
}

func firebaseSender(src oauth2.TokenSource, endpoint string) Provider {
	return func(ctx context.Context, t string, n Notice) Result {
		access, e := src.Token()
		if e != nil {
			return Retry
		}
		priority := "NORMAL"
		if n.Priority != "normal" {
			priority = "HIGH"
		}
		ttl := min(n.TTL, int64(2419200))
		msg := object{"token": t, "notification": object{"title": shorten(n.Title, 96), "body": shorten(n.Body, 320)},
			"data": object{"id": number(n.ID)}, "android": object{"priority": priority, "ttl": number(ttl) + "s", "notification": object{"channel_id": "wingbell_" + n.Priority, "tag": number(n.ID)}},
			"apns": object{"headers": object{"apns-expiration": number(now() + ttl)}, "payload": object{"aps": object{"sound": "default"}}}}
		out, r := post(ctx, endpoint, map[string]string{"Authorization": "Bearer " + access.AccessToken}, object{"message": msg})
		if r == Accepted && out["name"] == nil {
			return Uncertain
		}
		return r
	}
}

func xiaomi(secret, channel string) Provider {
	return func(ctx context.Context, t string, n Notice) Result {
		f := url.Values{"registration_id": {t}, "restricted_package_name": {"life.kancy.wingbell"}, "payload": {number(n.ID)}, "title": {shorten(n.Title, 32)}, "description": {shorten(n.Body, 64)}, "pass_through": {"0"}, "extra.notify_effect": {"1"}, "notify_id": {number(n.ID)}, "time_to_live": {number(min(n.TTL, 86400) * 1000)}}
		if channel != "" {
			f.Set("extra.channel_id", channel)
		}
		return code(ctx, "https://api.xmpush.xiaomi.com/v3/message/regid", map[string]string{"Authorization": "key=" + secret}, f, "0")
	}
}

// Only the single delivery worker accesses a provider's short-lived credential.
type credential struct {
	value string
	until int64
}

func (c *credential) get(ctx context.Context, endpoint string, data any, field string) string {
	if c.value != "" && now() < c.until {
		return c.value
	}
	out, _ := post(ctx, endpoint, nil, data)
	if nested, ok := out["data"].(map[string]any); ok {
		out = nested
	}
	c.value, _ = out[field].(string)
	c.until = now() + 1800
	return c.value
}
func oppo(key, master, configuredChannel, staticToken string) Provider {
	const base = "https://api.push.oppomobile.com/server/v1/"
	var auth credential
	return func(ctx context.Context, t string, n Notice) Result {
		token := staticToken
		if token == "" {
			stamp := number(time.Now().UnixMilli())
			token = auth.get(ctx, base+"auth", url.Values{"app_key": {key}, "timestamp": {stamp}, "sign": {hash(key + stamp + master)}}, "auth_token")
		}
		if token == "" {
			return Retry
		}
		channel := configuredChannel
		if channel == "" {
			channel = "wingbell_" + n.Priority
		}
		msg, _ := json.Marshal(object{"target_type": 2, "target_value": t, "notification": object{
			"title": shorten(n.Title, 32), "content": shorten(n.Body, 64), "channel_id": channel, "click_action_type": 0, "off_line": true, "off_line_ttl": min(n.TTL, 86400), "app_message_id": number(n.ID)}})
		state := code(ctx, base+"message/notification/unicast", map[string]string{"auth_token": token}, url.Values{"message": {string(msg)}}, "0")
		if state == Rejected {
			auth.value = ""
		}
		return state
	}
}

func vivo(appID int64, key, secret, staticToken string) Provider {
	const base = "https://api-push.vivo.com.cn"
	var auth credential
	return func(ctx context.Context, t string, n Notice) Result {
		token := staticToken
		if token == "" {
			stamp := time.Now().UnixMilli()
			sign := fmt.Sprintf("%x", md5.Sum([]byte(number(appID)+key+number(stamp)+secret)))
			token = auth.get(ctx, base+"/message/auth", object{"appId": appID, "appKey": key, "timestamp": stamp, "sign": sign}, "authToken")
		}
		if token == "" {
			return Retry
		}
		body := object{"appId": appID, "regId": t, "notifyType": 4, "title": shorten(n.Title, 20), "content": shorten(n.Body, 50), "skipType": 1, "classification": 0,
			"timeToLive": min(n.TTL, 86400), "requestId": number(n.ID) + "-" + hash(t)[:12]}
		out, result := post(ctx, base+"/message/send", map[string]string{"authToken": token}, body)
		state := vendorResult(out, result, "result", "0")
		if state == Rejected {
			auth.value = ""
		}
		return state
	}
}
func hms(honor bool, appID, id, secret, staticToken string) Provider {
	var auth credential
	authURL := "https://oauth-login.cloud.huawei.com/oauth2/v3/token"
	endpoint := "https://push-api.cloud.huawei.com/v1/" + url.PathEscape(appID) + "/messages:send"
	if honor {
		authURL = "https://iam.developer.honor.com/auth/token"
		endpoint = "https://push-api.cloud.honor.com/api/v1/" + url.PathEscape(appID) + "/sendMessage"
	}
	return func(ctx context.Context, t string, n Notice) Result {
		token := staticToken
		if token == "" {
			token = auth.get(ctx, authURL, url.Values{"client_id": {id}, "client_secret": {secret}, "grant_type": {"client_credentials"}}, "access_token")
		}
		if token == "" {
			return Retry
		}
		h := map[string]string{"Authorization": "Bearer " + token}
		notification := object{"title": shorten(n.Title, 32), "body": shorten(n.Body, 100)}
		android := object{"notification": notification, "ttl": number(min(n.TTL, 86400)) + "s"}
		msg := object{"token": []string{t}, "android": android}
		want := "80000000"
		if honor {
			h["timestamp"] = number(time.Now().UnixMilli())
			notification["clickAction"] = object{"type": 3}
			want = "200"
		} else {
			notification["click_action"] = object{"type": 3}
			msg = object{"validate_only": false, "message": msg}
		}
		state := code(ctx, endpoint, h, msg, want)
		if state == Rejected {
			auth.value = ""
		}
		return state
	}
}

func Providers() (map[string]Provider, error) {
	out := map[string]Provider{}
	env := func(k string) string { return os.Getenv("WINGBELL_" + k) }
	for _, name := range []string{"MI_SECRET", "OPPO_AUTH_TOKEN", "VIVO_AUTH_TOKEN", "HUAWEI_ACCESS_TOKEN", "HONOR_ACCESS_TOKEN", "FCM_ACCESS_TOKEN"} {
		if strings.ContainsAny(env(name), " \t\r\n") {
			return nil, fmt.Errorf("invalid WINGBELL_%s", name)
		}
	}
	if token := env("FCM_ACCESS_TOKEN"); token != "" {
		project := env("FCM_PROJECT_ID")
		if project == "" {
			return nil, errors.New("WINGBELL_FCM_PROJECT_ID is required with WINGBELL_FCM_ACCESS_TOKEN")
		}
		endpoint := "https://fcm.googleapis.com/v1/projects/" + url.PathEscape(project) + "/messages:send"
		out["fcm"] = firebaseSender(oauth2.StaticTokenSource(&oauth2.Token{AccessToken: token}), endpoint)
	} else if env("FCM_CREDENTIALS_JSON") != "" || env("FCM_CREDENTIALS") != "" {
		raw := []byte(env("FCM_CREDENTIALS_JSON"))
		if len(raw) == 0 {
			var err error
			raw, err = os.ReadFile(env("FCM_CREDENTIALS"))
			if err != nil {
				return nil, errors.New("cannot open Firebase service account")
			}
		}
		p, err := fcm(raw)
		if err != nil {
			return nil, err
		}
		out["fcm"] = p
	}
	if key := env("MI_SECRET"); key != "" {
		out["xiaomi"] = xiaomi(key, env("MI_CHANNEL"))
	}
	for _, group := range [][]string{
		{"VIVO_ID", "VIVO_AUTH_TOKEN", "VIVO_KEY", "VIVO_SECRET"},
		{"HUAWEI_ID", "HUAWEI_ACCESS_TOKEN", "HUAWEI_SECRET"},
		{"HONOR_ID", "HONOR_ACCESS_TOKEN", "HONOR_CLIENT_ID", "HONOR_SECRET"},
	} {
		id, token := env(group[0]), env(group[1])
		anySet, complete := id != "" || token != "", true
		for _, k := range group[2:] {
			anySet = anySet || env(k) != ""
			complete = complete && env(k) != ""
		}
		if anySet && (id == "" || (token == "" && !complete)) {
			return nil, fmt.Errorf("incomplete configuration for WINGBELL_%s", group[0])
		}
	}
	key, master, token := env("OPPO_KEY"), env("OPPO_MASTER"), env("OPPO_AUTH_TOKEN")
	if token != "" {
		out["oppo"] = oppo("", "", env("OPPO_CHANNEL"), token)
	} else if key != "" || master != "" {
		if key == "" || master == "" {
			return nil, errors.New("incomplete configuration for OPPO_KEY")
		}
		out["oppo"] = oppo(key, master, env("OPPO_CHANNEL"), "")
	}
	if id := env("VIVO_ID"); id != "" {
		v, e := strconv.ParseInt(id, 10, 64)
		if e != nil || v <= 0 {
			return nil, errors.New("invalid vivo app ID")
		}
		out["vivo"] = vivo(v, env("VIVO_KEY"), env("VIVO_SECRET"), env("VIVO_AUTH_TOKEN"))
	}
	if id := env("HUAWEI_ID"); id != "" {
		out["huawei"] = hms(false, id, id, env("HUAWEI_SECRET"), env("HUAWEI_ACCESS_TOKEN"))
	}
	if id := env("HONOR_ID"); id != "" {
		out["honor"] = hms(true, id, env("HONOR_CLIENT_ID"), env("HONOR_SECRET"), env("HONOR_ACCESS_TOKEN"))
	}
	return out, nil
}
