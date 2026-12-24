package webhost

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"testing/fstest"
	"time"
)

func sessionValue(secret string) string {
	return newSession().value(secret)
}

func TestLoginCookieAndProxy(t *testing.T) {
	var seen []string
	core := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer core-secret" {
			http.Error(w, "bad core auth", http.StatusUnauthorized)
			return
		}
		if r.Header.Get("Cookie") != "" {
			http.Error(w, "cookie leaked to core", http.StatusBadRequest)
			return
		}
		seen = append(seen, r.URL.Path+"?"+r.URL.RawQuery)
		_ = json.NewEncoder(w).Encode(map[string]string{"path": r.URL.Path, "query": r.URL.RawQuery})
	}))
	defer core.Close()

	handler := newHandler(options{
		Files:       fstest.MapFS{},
		CoreAddr:    core.Listener.Addr().String(),
		CoreSecret:  "core-secret",
		LoginSecret: "login-secret",
	})
	server := httptest.NewServer(handler)
	defer server.Close()

	client := &http.Client{CheckRedirect: func(req *http.Request, via []*http.Request) error {
		return http.ErrUseLastResponse
	}}

	// Unauthorized API requests are rejected before reaching the core.
	resp, err := client.Get(server.URL + "/api/version")
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", resp.StatusCode)
	}
	_ = resp.Body.Close()
	if len(seen) != 0 {
		t.Fatalf("core should not have been called, got %v", seen)
	}

	// Login link sets the session cookie and preserves other query parameters.
	noCookieClient := &http.Client{CheckRedirect: func(req *http.Request, via []*http.Request) error {
		return http.ErrUseLastResponse
	}}
	resp, err = noCookieClient.Get(server.URL + "/?token=login-secret&shell=mobile")
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusFound {
		t.Fatalf("expected 302, got %d", resp.StatusCode)
	}
	if loc := resp.Header.Get("Location"); loc != "/?shell=mobile" {
		t.Fatalf("unexpected redirect location %q", loc)
	}
	cookies := resp.Cookies()
	if len(cookies) != 1 || cookies[0].Name != sessionCookieName || !cookies[0].HttpOnly {
		t.Fatalf("unexpected cookies: %+v", cookies)
	}
	login := httptest.NewRequest("GET", "/", nil)
	login.AddCookie(cookies[0])
	if session, ok := readSession(login, "login-secret"); !ok || session.origin != "" {
		t.Fatal("unexpected login session")
	}
	_ = resp.Body.Close()

	// Cookie authorizes API calls; the proxy injects core auth and strips the cookie/token.
	req, _ := http.NewRequest(http.MethodGet, server.URL+"/api/proxies/Node%20A/delay?url=x&timeout=5000&token=login-secret", nil)
	req.AddCookie(cookies[0])
	resp, err = http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", resp.StatusCode, body)
	}
	if !strings.Contains(string(body), `"/proxies/Node A/delay"`) {
		t.Fatalf("unexpected proxied path response: %s", body)
	}
	if len(seen) != 1 || seen[0] != "/proxies/Node A/delay?timeout=5000&url=x" {
		t.Fatalf("unexpected core request: %v", seen)
	}

	// Bearer login secret is accepted as well.
	req, _ = http.NewRequest(http.MethodGet, server.URL+"/api/version", nil)
	req.Header.Set("Authorization", "Bearer login-secret")
	resp, err = http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("bearer auth failed: %d", resp.StatusCode)
	}
}

func TestProxyPreservesEncodedNameSegments(t *testing.T) {
	core := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, r.URL.EscapedPath())
	}))
	defer core.Close()
	handler := newHandler(options{
		Files:       fstest.MapFS{},
		CoreAddr:    core.Listener.Addr().String(),
		CoreSecret:  "core",
		LoginSecret: "login",
	})
	for _, path := range []string{"/proxies/HK%2FUS/delay", "/providers/proxies/Office%2FHome/Node%201%2F2/healthcheck"} {
		req := httptest.NewRequest(http.MethodGet, "/api"+path, nil)
		req.Header.Set("Authorization", "Bearer login")
		response := httptest.NewRecorder()
		handler.ServeHTTP(response, req)
		if response.Code != http.StatusOK || response.Body.String() != path {
			t.Errorf("path %q: got %d, %q", path, response.Code, response.Body.String())
		}
	}
}

func TestInvalidTokenAndShutdownBlocked(t *testing.T) {
	coreHits := 0
	core := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		coreHits++
		w.WriteHeader(http.StatusNoContent)
	}))
	defer core.Close()
	handler := newHandler(options{
		Files:       fstest.MapFS{},
		CoreAddr:    core.Listener.Addr().String(),
		CoreSecret:  "core",
		LoginSecret: "secret",
	})
	server := httptest.NewServer(handler)
	defer server.Close()

	resp, err := http.Get(server.URL + "/?token=wrong")
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401 for invalid token, got %d", resp.StatusCode)
	}

	req, _ := http.NewRequest(http.MethodPost, server.URL+"/api/cx/shutdown", nil)
	req.Header.Set("Authorization", "Bearer secret")
	resp, err = http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusForbidden {
		t.Fatalf("expected 403 for shutdown, got %d", resp.StatusCode)
	}
	if coreHits != 0 {
		t.Fatalf("core should not be called for shutdown, hits=%d", coreHits)
	}
}

func TestBlockedPrivateAPIsAndCrossSiteRequests(t *testing.T) {
	coreHits := 0
	core := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		coreHits++
		if r.Method == http.MethodPatch && r.Header.Get("If-Match") != `"current"` {
			t.Errorf("lost catalog revision during proxy")
		}
		w.WriteHeader(http.StatusNoContent)
	}))
	defer core.Close()
	server := httptest.NewServer(newHandler(options{
		Files:       fstest.MapFS{},
		CoreAddr:    core.Listener.Addr().String(),
		CoreSecret:  "core",
		LoginSecret: "login",
	}))
	defer server.Close()
	session := &http.Cookie{Name: sessionCookieName, Value: sessionValue("login")}

	blocked := []string{"/api/restart", "/api/restart/", "/api/upgrade", "/api/upgrade/ui", "/api/cx/shutdown"}
	for _, path := range blocked {
		req, _ := http.NewRequest(http.MethodPost, server.URL+path, strings.NewReader("{}"))
		req.Header.Set("Authorization", "Bearer login")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		_ = resp.Body.Close()
		if resp.StatusCode != http.StatusForbidden {
			t.Fatalf("%s: expected 403, got %d", path, resp.StatusCode)
		}
	}
	if coreHits != 0 {
		t.Fatalf("blocked endpoints reached the core %d times", coreHits)
	}

	patch := func(origin string, useCookie bool) int {
		req, _ := http.NewRequest(http.MethodPatch, server.URL+"/api/configs", strings.NewReader(`{"mode":"direct"}`))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("If-Match", `"current"`)
		if origin != "" {
			req.Header.Set("Origin", origin)
		}
		if useCookie {
			req.AddCookie(session)
		} else {
			req.Header.Set("Authorization", "Bearer login")
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		_ = resp.Body.Close()
		return resp.StatusCode
	}
	if code := patch("https://evil.example", true); code != http.StatusForbidden {
		t.Fatalf("cross-site cookie PATCH: %d", code)
	}
	if code := patch("", true); code != http.StatusForbidden {
		t.Fatalf("cookie PATCH without Origin: %d", code)
	}
	if code := patch(server.URL, true); code != http.StatusNoContent {
		t.Fatalf("same-origin cookie PATCH: %d", code)
	}
	if code := patch("", false); code != http.StatusNoContent {
		t.Fatalf("bearer PATCH without Origin: %d", code)
	}
	if coreHits != 2 {
		t.Fatalf("expected only the two authorized requests, got %d", coreHits)
	}

	ws := func(origin string, cookie bool) int {
		req, _ := http.NewRequest(http.MethodGet, server.URL+"/api/traffic", nil)
		req.Header.Set("Upgrade", "websocket")
		req.Header.Set("Connection", "Upgrade")
		if origin != "" {
			req.Header.Set("Origin", origin)
		}
		if cookie {
			req.AddCookie(session)
		} else {
			req.Header.Set("Authorization", "Bearer login")
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		_ = resp.Body.Close()
		return resp.StatusCode
	}
	if code := ws("https://evil.example", true); code != http.StatusForbidden {
		t.Fatalf("cross-site websocket upgrade: %d", code)
	}
	if code := ws("", true); code != http.StatusForbidden {
		t.Fatalf("cookie websocket upgrade without Origin: %d", code)
	}
	if code := ws("", false); code != http.StatusNoContent {
		t.Fatalf("bearer websocket probe: %d", code)
	}
}

func TestCookieOriginAndForwarding(t *testing.T) {
	h := newHandler(options{
		LoginSecret: "test", Files: fstest.MapFS{},
		Profiles: http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(204) }),
	})
	for _, tc := range []struct {
		target, origin, forwarded, proto string
		local, allow, secure             bool
	}{
		{"http://[::1]:80", "http://[::1]", "", "", false, true, false},
		{"https://[::1]", "https://[0:0:0:0:0:0:0:1]:443", "", "", false, true, true},
		{"http://[::1]:8080", "http://[::1]", "", "", false, false, false},
		{"http://lan.example:8080", "http://LAN.example:8080", "", "", false, true, false},
		{"http://lan.example", "http://lan.example/path", "", "", false, false, false},
		{"http://lan.example", "http://user@lan.example", "", "", false, false, false},
		{"http://lan.example", "http://other.example", "other.example", "", false, false, false},
		{"http://lan.example", "https://lan.example", "", "https", false, false, true},
		{"http://lan.example", "https://lan.example", "", "https", true, true, true},
		{"http://lan.example", "https://other.example", "other.example", "https", true, false, true},
		{"http://lan.example", "https://console.example", "console.example", "https", false, false, true},
		{"http://console.example", "https://console.example", "", "https", false, false, true},
		{"http://lan.example", "https://console.example", "console.example:8443", "https", false, false, true},
		{"http://lan.example", "https://console.example", "other.example, console.example", "https", false, false, true},
	} {
		request := func(method, path string) *httptest.ResponseRecorder {
			r := httptest.NewRequest(method, tc.target+path, nil)
			if tc.local {
				r.RemoteAddr = "[::1]:1234"
			}
			r.Header.Set("Origin", tc.origin)
			if tc.forwarded != "" {
				r.Header.Set("X-Forwarded-Host", tc.forwarded)
			}
			if tc.proto != "" {
				r.Header.Set("X-Forwarded-Proto", tc.proto)
			}
			r.AddCookie(&http.Cookie{Name: sessionCookieName, Value: sessionValue("test")})
			w := httptest.NewRecorder()
			h.ServeHTTP(w, r)
			return w
		}
		if w := request("PUT", profilesPath); (w.Code == 204) != tc.allow || w.Code != 204 && w.Code != 403 {
			t.Errorf("%+v: status %d", tc, w.Code)
		}
		cookies := request("GET", "/?token=test").Result().Cookies()
		if len(cookies) != 1 || cookies[0].Secure != tc.secure {
			t.Errorf("%+v: unexpected cookie security", tc)
		}
	}
}

func TestGatewayRewritesHost(t *testing.T) {
	const (
		backend  = "http://container:8080"
		external = "https://app-7080.example.org"
	)
	ok := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(204) })
	h := newAPIHandler(options{LoginSecret: "login", Profiles: ok}, ok)
	request := func(method, path string, cookie *http.Cookie, headers http.Header, want int) *http.Response {
		t.Helper()
		r := httptest.NewRequest(method, backend+path, nil)
		if cookie != nil {
			r.AddCookie(cookie)
		}
		for key, values := range headers {
			for _, value := range values {
				r.Header.Add(key, value)
			}
		}
		if method == "GET" && path != profilesPath {
			r.Header.Set("Connection", "Upgrade")
			r.Header.Set("Upgrade", "websocket")
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != want || w.Header().Get("Access-Control-Allow-Origin") != "" {
			t.Fatalf("%s %s %v: status %d, want %d without CORS", method, path, headers, w.Code, want)
		}
		return w.Result()
	}

	// A browser cannot set the custom header from another origin. A preflight
	// must never grant access, including when a gateway sends cookies with it.
	original := webSession{expires: time.Now().Add(time.Hour).Unix()}
	login := &http.Cookie{Name: sessionCookieName, Value: original.value("login")}
	preflight := http.Header{"Origin": {external}, "Access-Control-Request-Method": {"GET"},
		"Access-Control-Request-Headers": {"X-ClashX-Origin"}}
	request("OPTIONS", profilesPath, nil, preflight, 401)
	request("OPTIONS", profilesPath, login, preflight, 403)
	start := http.Header{"X-ClashX-Origin": {external}, "Sec-Fetch-Site": {"same-origin"}}
	request("GET", profilesPath, nil, start, 401)
	for _, headers := range []http.Header{
		{"X-ClashX-Origin": {external, external}},
		{"X-ClashX-Origin": {"http://app-7080.example.org"}},
		{"X-ClashX-Origin": {external + "/path"}},
		{"X-ClashX-Origin": {external}, "Origin": {"https://other.example.org"}},
		{"X-ClashX-Origin": {external}, "Sec-Fetch-Site": {"same-site"}},
		{"X-ClashX-Origin": {external}, "Sec-Fetch-Site": {"cross-site"}},
		{"X-ClashX-Origin": {external}, "Sec-Fetch-Site": {"none"}},
		{"X-ClashX-Origin": {external}, "Sec-Fetch-Site": {"same-origin", "same-site"}},
	} {
		if cookies := request("GET", profilesPath, login, headers, 403).Cookies(); len(cookies) != 0 {
			t.Fatal("rejected request changed session")
		}
	}
	cookies := request("GET", profilesPath, login, start, 204).Cookies()
	if len(cookies) != 1 || !cookies[0].Secure || !cookies[0].HttpOnly || cookies[0].Domain != "" {
		t.Fatal("expected one secure, host-only session")
	}
	bound := cookies[0]
	request("GET", profilesPath, bound, http.Header{"X-ClashX-Origin": {"https://other.example.org"}}, 403)
	expected := webSession{expires: original.expires, origin: external + ":443"}
	if bound.Value != expected.value("login") {
		t.Fatal("origin or original expiry was not preserved")
	}
	if cookies := request("GET", profilesPath, bound, start, 204).Cookies(); len(cookies) != 0 {
		t.Fatal("repeat reads must not renew the session")
	}
	tampered := *bound
	tampered.Value = strings.Replace(bound.Value, "app-7080", "other", 1)
	request("GET", profilesPath, &tampered, nil, 401)

	// The gateway may omit forwarding headers and Chromium may omit Fetch
	// Metadata on WebSocket upgrades. Only the bound origin can use this cookie.
	for _, op := range []struct{ method, path string }{
		{"PUT", "/api/proxies/example"}, {"PATCH", "/api/configs"}, {"PUT", profilesPath},
		{"GET", "/api/cx/traffic"}, {"GET", "/api/cx/logs"}, {"GET", "/api/cx/network"},
	} {
		request(op.method, op.path, login, http.Header{"Origin": {external}, "X-ClashX-Origin": {external}}, 403)
		request(op.method, op.path, bound, http.Header{"Origin": {external}}, 204)
		request(op.method, op.path, login, http.Header{"Origin": {backend}}, 204)
		for _, headers := range []http.Header{
			nil, {"Origin": {"null"}}, {"Origin": {backend}}, {"Origin": {external, external}},
			{"Origin": {external + ":8443"}}, {"Origin": {"https://other.example.org"}},
			{"Origin": {external}, "Sec-Fetch-Site": {"same-site"}},
			{"Origin": {external}, "Sec-Fetch-Site": {"cross-site"}},
		} {
			request(op.method, op.path, bound, headers, 403)
		}
	}
}

func TestStaticFilesAndContentTypes(t *testing.T) {
	server := httptest.NewServer(newHandler(options{
		Files: fstest.MapFS{
			"index.html":               {Data: []byte("<html>clashx-app</html>")},
			"canvaskit/canvaskit.wasm": {Data: []byte("wasm")},
		},
		CoreAddr:    "127.0.0.1:1",
		CoreSecret:  "core",
		LoginSecret: "login",
	}))
	defer server.Close()

	resp, err := http.Get(server.URL + "/")
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), "clashx-app") {
		t.Fatalf("index not served: %d %s", resp.StatusCode, body)
	}
	resp, err = http.Get(server.URL + "/canvaskit/canvaskit.wasm")
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if got := resp.Header.Get("Content-Type"); got != "application/wasm" {
		t.Fatalf("unexpected wasm content type %q", got)
	}
	if got := loginURL("https://example.test/", "a+b &c#d"); got != "https://example.test/?token=a%2Bb+%26c%23d" {
		t.Fatalf("unexpected login url %q", got)
	}
}

func TestSessionExpiryAndCrossSiteRead(t *testing.T) {
	handler := newHandler(options{Files: fstest.MapFS{}, LoginSecret: "test"})
	expired := webSession{expires: time.Now().Add(-time.Second).Unix()}.value("test")
	for _, tc := range []struct {
		value, site string
		status      int
	}{{expired, "same-origin", 401}, {sessionValue("test"), "cross-site", 403}, {sessionValue("test"), "same-site", 403}} {
		req := httptest.NewRequest("GET", "/api/configs", nil)
		req.AddCookie(&http.Cookie{Name: sessionCookieName, Value: tc.value})
		req.Header.Set("Sec-Fetch-Site", tc.site)
		response := httptest.NewRecorder()
		handler.ServeHTTP(response, req)
		if response.Code != tc.status {
			t.Fatalf("got %d, expected %d", response.Code, tc.status)
		}
	}
}
