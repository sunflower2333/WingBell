package bell

import (
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"testing"

	"golang.org/x/oauth2"
)

type mockTransport func(*http.Request) (*http.Response, error)

func (fn mockTransport) RoundTrip(r *http.Request) (*http.Response, error) { return fn(r) }
func response(text string) *http.Response {
	return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(text)), Header: http.Header{}}
}

// Intercept all requests. No vendor accounts, phones or networks are required.
func TestVendorRequests(t *testing.T) {
	old := client
	t.Cleanup(func() { client = old })
	google := firebaseSender(oauth2.StaticTokenSource(&oauth2.Token{AccessToken: "access"}), "https://fcm.googleapis.com/test")
	cases := []struct {
		name     string
		deliver  Provider
		endpoint string
		success  string
	}{
		{"xiaomi", xiaomi("fake", ""), "api.xmpush.xiaomi.com", `{"code":0}`},
		{"oppo", oppo("fake", "fake", "", ""), "api.push.oppomobile.com", `{"code":0}`},
		{"vivo", vivo(42, "fake", "fake", ""), "api-push.vivo.com.cn", `{"result":0}`},
		{"huawei", hms(false, "42", "42", "fake", ""), "push-api.cloud.huawei.com", `{"code":"80000000"}`},
		{"honor", hms(true, "42", "42", "fake", ""), "push-api.cloud.honor.com", `{"code":200}`},
		{"fcm", google, "fcm.googleapis.com", `{"name":"result"}`},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			sent := 0
			client = &http.Client{Transport: mockTransport(func(req *http.Request) (*http.Response, error) {
				if req.URL.Scheme != "https" || req.Method != "POST" {
					t.Fatal("expected HTTPS POST")
				}
				switch req.URL.Path {
				case "/message/auth":
					return response(`{"result":0,"authToken":"access"}`), nil
				case "/server/v1/auth":
					return response(`{"code":0,"data":{"auth_token":"access"}}`), nil
				case "/oauth2/v3/token", "/auth/token":
					return response(`{"access_token":"access"}`), nil
				}
				if req.URL.Host != tc.endpoint {
					t.Fatal(req.URL.Host)
				}
				if req.Header.Get("Authorization") == "" && req.Header.Get("authToken") == "" && req.Header.Get("auth_token") == "" {
					t.Fatal("missing authentication")
				}
				var payload string
				if req.Header.Get("Content-Type") == "application/json" {
					data, _ := io.ReadAll(req.Body)
					if !json.Valid(data) {
						t.Fatal("invalid JSON")
					}
					payload = string(data)
				} else {
					if err := req.ParseForm(); err != nil {
						t.Fatal(err)
					}
					if tc.name == "oppo" {
						payload = req.Form.Get("message")
					} else {
						payload = req.Form.Get("registration_id") + req.Form.Get("description")
					}
				}
				if !strings.Contains(payload, "device-42") || !strings.Contains(payload, "message") {
					t.Fatal("missing token or body")
				}
				sent++
				return response(tc.success), nil
			})}
			n := Notice{ID: 7, Title: "Test", Body: "message", Priority: "high", TTL: 60}
			if result := tc.deliver(t.Context(), "device-42", n); result != Accepted || sent != 1 {
				t.Fatalf("result=%v sends=%d", result, sent)
			}
		})
	}
}

func TestOppoFromEnvironment(t *testing.T) {
	for _, name := range []string{"KEY", "MASTER", "AUTH_TOKEN"} {
		t.Setenv("WINGBELL_OPPO_"+name, "")
	}
	providers, err := Providers()
	if err != nil || providers["oppo"] != nil {
		t.Fatal("OPPO should be optional")
	}
	t.Setenv("WINGBELL_OPPO_AUTH_TOKEN", "token-from-env")
	providers, err = Providers()
	if err != nil || providers["oppo"] == nil {
		t.Fatal("missing OPPO provider")
	}
	old := client
	t.Cleanup(func() { client = old })
	client = &http.Client{Transport: mockTransport(func(req *http.Request) (*http.Response, error) {
		if req.URL.Path != "/server/v1/message/notification/unicast" || req.Header.Get("auth_token") != "token-from-env" {
			t.Fatal("expected direct token authentication")
		}
		return response(`{"code":0}`), nil
	})}
	if providers["oppo"](t.Context(), "phone", Notice{TTL: 60}) != Accepted {
		t.Fatal("notification rejected")
	}
}

func TestVendorEnvironmentTokens(t *testing.T) {
	old := client
	t.Cleanup(func() { client = old })
	for name, value := range map[string]string{
		"MI_SECRET": "mi", "VIVO_ID": "42", "VIVO_AUTH_TOKEN": "vivo",
		"HUAWEI_ID": "43", "HUAWEI_ACCESS_TOKEN": "huawei", "HONOR_ID": "44", "HONOR_ACCESS_TOKEN": "honor",
		"FCM_PROJECT_ID": "project", "FCM_ACCESS_TOKEN": "fcm",
	} {
		t.Setenv("WINGBELL_"+name, value)
	}
	providers, err := Providers()
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct{ name, header, expected, result string }{
		{"xiaomi", "Authorization", "key=mi", `{"code":0}`},
		{"vivo", "authToken", "vivo", `{"result":0}`},
		{"huawei", "Authorization", "Bearer huawei", `{"code":"80000000"}`},
		{"honor", "Authorization", "Bearer honor", `{"code":200}`},
		{"fcm", "Authorization", "Bearer fcm", `{"name":"ok"}`},
	} {
		client = &http.Client{Transport: mockTransport(func(r *http.Request) (*http.Response, error) {
			if r.Header.Get(tc.header) != tc.expected {
				t.Fatal(tc.name, "unexpected authentication")
			}
			return response(tc.result), nil
		})}
		if providers[tc.name] == nil || providers[tc.name](t.Context(), "device", Notice{TTL: 10}) != Accepted {
			t.Fatal(tc.name)
		}
	}
	t.Setenv("WINGBELL_HUAWEI_ID", "")
	if _, err = Providers(); err == nil {
		t.Fatal("expected missing app ID error")
	}
}

func TestAmbiguousDeliveryDoesNotFailOver(t *testing.T) {
	old := client
	t.Cleanup(func() { client = old })
	for status, want := range map[int]Result{200: Uncertain, 400: Rejected, 429: Retry, 500: Uncertain, 503: Retry} {
		client = &http.Client{Transport: mockTransport(func(*http.Request) (*http.Response, error) {
			r := response("{}")
			r.StatusCode = status
			return r, nil
		})}
		if result := xiaomi("test", "")(t.Context(), "device", Notice{TTL: 60}); result != want {
			t.Fatalf("HTTP %d returned %v", status, result)
		}
	}
}
