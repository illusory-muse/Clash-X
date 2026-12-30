package cxcore

import (
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	C "github.com/metacubex/mihomo/constant"
)

func TestProviderURLEditReusesPreviousCache(t *testing.T) {
	oldServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("proxies:\n  - {name: old, type: socks5, server: 127.0.0.1, port: 1080}\n"))
	}))
	defer oldServer.Close()
	requested := make(chan struct{}, 1)
	newServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case requested <- struct{}{}:
		default:
		}
		w.WriteHeader(http.StatusOK)
		if flusher, ok := w.(http.Flusher); ok {
			flusher.Flush()
		}
		time.Sleep(1500 * time.Millisecond)
		_, _ = w.Write([]byte("proxies:\n  - {name: new, type: socks5, server: 127.0.0.1, port: 1080}\n"))
	}))
	defer newServer.Close()

	_, ctrl, secret := startTestCore(t, "mode: rule\nrules: [\"MATCH,DIRECT\"]")
	config := func(url string) string {
		return fmt.Sprintf("mixed-port: 7890\nallow-lan: false\nproxy-providers:\n  p: {type: http, url: %s, interval: 3600}\nproxy-groups:\n  - {name: G, type: select, use: [p]}\nrules: ['MATCH,DIRECT']\n", url)
	}
	if resp, body := controlRequest(t, http.MethodPut, "http://"+ctrl+"/configs?force=true", secret, []byte(fmt.Sprintf(`{"payload":%q}`, config(oldServer.URL)))); resp.StatusCode != http.StatusNoContent {
		t.Fatalf("first apply: %s %s", resp.Status, body)
	}
	oldCache := C.Path.GetPathByHash("proxies", oldServer.URL)
	if info, err := os.Stat(oldCache); err != nil || !info.Mode().IsRegular() {
		t.Fatalf("old cache missing: %v", err)
	}
	start := time.Now()
	if resp, body := controlRequest(t, http.MethodPut, "http://"+ctrl+"/configs?force=true", secret, []byte(fmt.Sprintf(`{"payload":%q}`, config(newServer.URL)))); resp.StatusCode != http.StatusNoContent {
		t.Fatalf("second apply: %s %s", resp.Status, body)
	}
	if elapsed := time.Since(start); elapsed > 500*time.Millisecond {
		t.Fatalf("URL edit blocked for %v", elapsed)
	}
	newCache := C.Path.GetPathByHash("proxies", newServer.URL)
	if data, err := os.ReadFile(newCache); err != nil || len(data) == 0 {
		t.Fatalf("new cache missing: %v", err)
	}
	select {
	case <-requested:
	case <-time.After(2 * time.Second):
		t.Fatal("new provider URL was not refreshed in the background")
	}
	deadline := time.Now().Add(3 * time.Second)
	for {
		data, err := os.ReadFile(newCache)
		if err == nil && strings.Contains(string(data), "name: new") {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("new provider cache was not refreshed: %v %q", err, data)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func TestFailedApplyRemovesMigratedProviderCache(t *testing.T) {
	oldServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("proxies:\n  - {name: old, type: socks5, server: 127.0.0.1, port: 1080}\n"))
	}))
	defer oldServer.Close()
	newServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("proxies:\n  - {name: new, type: socks5, server: 127.0.0.1, port: 1080}\n"))
	}))
	defer newServer.Close()
	_, ctrl, secret := startTestCore(t, "mode: rule\nrules: [\"MATCH,DIRECT\"]")
	config := func(url string) string {
		return fmt.Sprintf("mixed-port: 7890\nallow-lan: false\nproxy-providers:\n  p: {type: http, url: %s, interval: 3600}\nproxy-groups:\n  - {name: G, type: select, use: [p]}\nrules: ['MATCH,DIRECT']\n", url)
	}
	if resp, body := controlRequest(t, http.MethodPut, "http://"+ctrl+"/configs?force=true", secret, []byte(fmt.Sprintf(`{"payload":%q}`, config(oldServer.URL)))); resp.StatusCode != http.StatusNoContent {
		t.Fatalf("first apply: %s %s", resp.Status, body)
	}
	next, err := parseRuntime([]byte(config(newServer.URL)))
	if err != nil {
		t.Fatal(err)
	}
	newCache := C.Path.GetPathByHash("proxies", newServer.URL)
	if err := currentController.runtime.replace(next, func() error { return errors.New("injected publish failure") }); err == nil {
		t.Fatal("expected injected publish failure")
	}
	if _, err := os.Stat(newCache); !os.IsNotExist(err) {
		t.Fatalf("failed apply left migrated cache behind: %v", err)
	}
}
