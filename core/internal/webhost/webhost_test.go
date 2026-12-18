package webhost

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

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

	webDir := t.TempDir()
	if err := os.WriteFile(filepath.Join(webDir, "index.html"), []byte("<html>clashx</html>"), 0o644); err != nil {
		t.Fatal(err)
	}
	handler := NewHandler(Options{
		WebDir:      webDir,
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
	if len(cookies) != 1 || cookies[0].Name != SessionCookieName || !cookies[0].HttpOnly {
		t.Fatalf("unexpected cookies: %+v", cookies)
	}
	if cookies[0].Value != SessionValue("login-secret") {
		t.Fatalf("unexpected cookie value")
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

func TestInvalidTokenAndShutdownBlocked(t *testing.T) {
	coreHits := 0
	core := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		coreHits++
		w.WriteHeader(http.StatusNoContent)
	}))
	defer core.Close()
	handler := NewHandler(Options{
		WebDir:      t.TempDir(),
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

func TestStaticFilesAndContentTypes(t *testing.T) {
	webDir := t.TempDir()
	if err := os.WriteFile(filepath.Join(webDir, "index.html"), []byte("<html>clashx-app</html>"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(webDir, "canvaskit"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(webDir, "canvaskit", "canvaskit.wasm"), []byte("wasm"), 0o644); err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(NewHandler(Options{
		WebDir:      webDir,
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
	if got := LoginURL("http://192.168.1.2:8080/", "abc"); got != "http://192.168.1.2:8080/?token=abc" {
		t.Fatalf("unexpected login url %q", got)
	}
}
