package webhost

import (
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"testing/fstest"
	"time"
)

func subscriptionTestServer(t *testing.T, upstream *httptest.Server, client *http.Client) *httptest.Server {
	t.Helper()
	if client == nil && upstream != nil {
		client = upstream.Client()
	}
	var service *subscriptionService
	if client != nil {
		service = newSubscriptionServiceWithClient(client)
	} else {
		service = newSubscriptionService()
	}
	handler := newHandler(options{
		Files:         fstest.MapFS{},
		CoreAddr:      "127.0.0.1:1",
		CoreSecret:    "core-secret",
		LoginSecret:   "login-secret",
		Subscriptions: service,
	})
	server := httptest.NewServer(handler)
	t.Cleanup(server.Close)
	return server
}

func subscriptionRequest(t *testing.T, serverURL, body, origin string, cookie bool) *http.Response {
	t.Helper()
	req, err := http.NewRequest(http.MethodPost, serverURL+subscriptionEndpoint, strings.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	if origin != "" {
		req.Header.Set("Origin", origin)
	}
	if cookie {
		req.AddCookie(&http.Cookie{Name: sessionCookieName, Value: sessionValue("login-secret")})
	} else {
		req.Header.Set("Authorization", "Bearer login-secret")
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	return resp
}

func errorMessage(t *testing.T, resp *http.Response) string {
	t.Helper()
	defer resp.Body.Close()
	var payload struct {
		Message string `json:"message"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&payload); err != nil {
		t.Fatalf("expected JSON error: %v", err)
	}
	return payload.Message
}

func TestSubscriptionFetchUsesAuthenticatedHost(t *testing.T) {
	var hits atomic.Int32
	var gotUA, gotAccept, gotQuery string
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		if r.Method != http.MethodGet {
			t.Errorf("upstream method = %s", r.Method)
		}
		gotUA = r.Header.Get("User-Agent")
		gotAccept = r.Header.Get("Accept")
		gotQuery = r.URL.Query().Get("token")
		_, _ = io.WriteString(w, "rules: [\"MATCH,DIRECT\"]\n")
	}))
	defer upstream.Close()

	server := subscriptionTestServer(t, upstream, nil)
	target := upstream.URL + "/subscribe?token=a%2Bb"
	body, _ := json.Marshal(map[string]string{"url": target})

	// Unauthenticated calls never reach the subscription server.
	req, _ := http.NewRequest(http.MethodPost, server.URL+subscriptionEndpoint, strings.NewReader(string(body)))
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized || hits.Load() != 0 {
		t.Fatalf("unauthenticated: status=%d hits=%d", resp.StatusCode, hits.Load())
	}

	// A cookie-authenticated mutation from another site is rejected (CSRF).
	resp = subscriptionRequest(t, server.URL, string(body), "https://evil.example", true)
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusForbidden || hits.Load() != 0 {
		t.Fatalf("cross-site: status=%d hits=%d", resp.StatusCode, hits.Load())
	}

	// Bearer API clients and same-origin cookie sessions can both fetch.
	for _, cookie := range []bool{false, true} {
		origin := ""
		if cookie {
			origin = server.URL
		}
		resp = subscriptionRequest(t, server.URL, string(body), origin, cookie)
		raw, err := io.ReadAll(resp.Body)
		_ = resp.Body.Close()
		if err != nil {
			t.Fatal(err)
		}
		if resp.StatusCode != http.StatusOK || string(raw) != "rules: [\"MATCH,DIRECT\"]\n" {
			t.Fatalf("cookie=%v: status=%d body=%q", cookie, resp.StatusCode, raw)
		}
		if resp.Header.Get("Content-Type") != "text/plain; charset=utf-8" ||
			resp.Header.Get("Cache-Control") != "no-store" ||
			resp.Header.Get("X-Content-Type-Options") != "nosniff" {
			t.Fatalf("missing response protection headers: %v", resp.Header)
		}
	}
	if hits.Load() != 2 || gotUA != subscriptionRequestUserAgent || gotAccept != "*/*" || gotQuery != "a+b" {
		t.Fatalf("upstream request mismatch: hits=%d ua=%q accept=%q query=%q", hits.Load(), gotUA, gotAccept, gotQuery)
	}

	// Only POST is accepted.
	req, _ = http.NewRequest(http.MethodGet, server.URL+subscriptionEndpoint, nil)
	req.Header.Set("Authorization", "Bearer login-secret")
	resp, err = http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusMethodNotAllowed || resp.Header.Get("Allow") != http.MethodPost || hits.Load() != 2 {
		t.Fatalf("GET: status=%d allow=%q hits=%d", resp.StatusCode, resp.Header.Get("Allow"), hits.Load())
	}

	for _, malformed := range []string{"", "{", `{"url": 3}`, `{"url":"https://example.test","extra":true}`, `{"url":"https://example.test"} {}`} {
		resp = subscriptionRequest(t, server.URL, malformed, "", false)
		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("malformed %q: status=%d", malformed, resp.StatusCode)
		}
		_ = errorMessage(t, resp)
	}
	for _, invalid := range []string{
		"", "ftp://example.test/sub", "http:///missing", "https://example.test:70000/sub",
		"https://example.test/sub path", strings.Repeat("a", maxSubscriptionURLBytes+1),
	} {
		raw, _ := json.Marshal(map[string]string{"url": invalid})
		resp = subscriptionRequest(t, server.URL, string(raw), "", false)
		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("invalid URL %q: status=%d", invalid, resp.StatusCode)
		}
		_ = errorMessage(t, resp)
	}
}

func TestSubscriptionFetchErrorsAndLimits(t *testing.T) {
	hits := atomic.Int32{}
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		switch r.URL.Path {
		case "/missing":
			http.Error(w, "no such subscription", http.StatusNotFound)
		case "/large":
			_, _ = w.Write([]byte(strings.Repeat("x", maxSubscriptionResponseBytes+1)))
		case "/slow":
			time.Sleep(150 * time.Millisecond)
			_, _ = io.WriteString(w, "rules: []")
		case "/redirect-missing":
			http.Redirect(w, r, "/missing", http.StatusFound)
		case "/loop":
			http.Redirect(w, r, "/loop", http.StatusFound)
		default:
			_, _ = io.WriteString(w, "rules: []")
		}
	}))
	defer upstream.Close()

	server := subscriptionTestServer(t, upstream, nil)
	fast := &http.Client{Transport: upstream.Client().Transport, Timeout: 50 * time.Millisecond}
	slowServer := subscriptionTestServer(t, upstream, fast)

	for _, test := range []struct {
		serverURL string
		path      string
		status    int
		message   string
	}{
		{server.URL, "/missing", http.StatusBadGateway, "订阅拉取失败：服务器返回 HTTP 404"},
		{server.URL, "/large", http.StatusRequestEntityTooLarge, "订阅内容过大（最大 4 MB）"},
		{slowServer.URL, "/slow", http.StatusGatewayTimeout, "订阅拉取超时，请检查网络或链接"},
		{server.URL, "/redirect-missing", http.StatusBadGateway, "订阅拉取失败：服务器返回 HTTP 404"},
		{server.URL, "/loop", http.StatusBadRequest, "订阅地址重定向次数过多或跳转地址无效"},
	} {
		raw, _ := json.Marshal(map[string]string{"url": upstream.URL + test.path})
		resp := subscriptionRequest(t, test.serverURL, string(raw), "", false)
		if resp.StatusCode != test.status {
			t.Fatalf("%s: status=%d, want %d", test.path, resp.StatusCode, test.status)
		}
		if message := errorMessage(t, resp); message != test.message {
			t.Fatalf("%s: message=%q, want %q", test.path, message, test.message)
		}
	}
	if hits.Load() == 0 {
		t.Fatal("upstream was never reached")
	}

	// Request bodies are capped before JSON decoding.
	oversized := `{"url":"` + strings.Repeat("a", maxSubscriptionRequestBytes) + `"}`
	resp := subscriptionRequest(t, server.URL, oversized, "", false)
	if resp.StatusCode != http.StatusRequestEntityTooLarge {
		t.Fatalf("oversized request: status=%d", resp.StatusCode)
	}
	_ = errorMessage(t, resp)
}

func TestStoredSubscriptionURLValidationDoesNotResolveHosts(t *testing.T) {
	for _, u := range []string{"https://provider.example:8443/list?token=test", "https://[2606:4700:4700::1111]/list", "http://8.8.8.8/list"} {
		if !validStoredSubscriptionURL(u, true) {
			t.Errorf("rejected a public URL: %s", u)
		}
	}
	for _, u := range []string{"http://localhost/", "https://device.lan./", "https://127.0.0.1./", "http://127.1/list", "https://[::10.0.0.1]/", "https://[fe80::3%25eth0]/"} {
		if validStoredSubscriptionURL(u, true) || !validStoredSubscriptionURL(u, false) {
			t.Errorf("expected only an older catalog to retain %s", u)
		}
	}
}

func TestSubscriptionFetchBlocksPrivateAndReservedAddresses(t *testing.T) {
	var hits atomic.Int32
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		_, _ = io.WriteString(w, "rules: []")
	}))
	defer upstream.Close()

	// Production service: no test transport override, so loopback must be blocked.
	server := subscriptionTestServer(t, nil, nil)
	raw, _ := json.Marshal(map[string]string{"url": upstream.URL + "/sub"})
	resp := subscriptionRequest(t, server.URL, string(raw), "", false)
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("loopback subscription: status=%d", resp.StatusCode)
	}
	if message := errorMessage(t, resp); !strings.Contains(message, "本机、内网或保留地址") {
		t.Fatalf("unexpected message %q", message)
	}
	if hits.Load() != 0 {
		t.Fatalf("blocked target was contacted %d times", hits.Load())
	}

	for _, test := range []struct {
		ip      string
		allowed bool
	}{
		{"8.8.8.8", true}, {"1.1.1.1", true}, {"2606:4700:4700::1111", true}, {"::ffff:8.8.8.8", true},
		{"127.0.0.1", false}, {"10.1.2.3", false}, {"172.16.0.1", false}, {"192.168.1.10", false},
		{"169.254.169.254", false}, {"100.64.0.1", false}, {"100.100.100.200", false},
		{"100.128.0.1", true}, {"0.0.0.0", false}, {"192.0.0.8", false}, {"198.18.0.1", false},
		{"192.0.2.10", false}, {"198.51.100.20", false}, {"203.0.113.9", false}, {"224.0.0.1", false},
		{"255.255.255.255", false}, {"::1", false}, {"::", false}, {"fc00::1", false},
		{"fe80::1", false}, {"ff02::1", false}, {"2001:db8::1", false}, {"::ffff:127.0.0.1", false},
		{"::127.0.0.1", false}, {"::10.0.0.1", false}, {"fec0::1", false}, {"feff::1", false},
		{"2001::1", false}, {"2001:0:ffff::1", false}, {"2001:4860:4860::8888", true},
	} {
		if got := isPublicSubscriptionIP(net.ParseIP(test.ip)); got != test.allowed {
			t.Errorf("isPublicSubscriptionIP(%s)=%v, want %v", test.ip, got, test.allowed)
		}
	}
}
