package cxcore

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type asyncResponse struct {
	status int
	body   []byte
	err    error
}

func asyncControlRequest(method, target, secret string, body []byte) <-chan asyncResponse {
	result := make(chan asyncResponse, 1)
	go func() {
		req, err := http.NewRequest(method, target, bytes.NewReader(body))
		if err != nil {
			result <- asyncResponse{err: err}
			return
		}
		req.Header.Set("Authorization", "Bearer "+secret)
		req.Header.Set("Content-Type", "application/json")
		resp, err := (&http.Client{Timeout: 10 * time.Second}).Do(req)
		if err != nil {
			result <- asyncResponse{err: err}
			return
		}
		payload, readErr := io.ReadAll(resp.Body)
		_ = resp.Body.Close()
		result <- asyncResponse{status: resp.StatusCode, body: payload, err: readErr}
	}()
	return result
}

func providerRefreshConfig(proxyURL, ruleURL string) string {
	return fmt.Sprintf(`proxy-providers:
  feed: {type: http, url: %q}
rule-providers:
  ruleset: {type: http, behavior: domain, format: yaml, url: %q}
proxy-groups:
  - {name: Example, type: select, use: [feed]}
`, proxyURL, ruleURL)
}

func TestProviderRefreshUpdatesHTTPProviders(t *testing.T) {
	var mu sync.Mutex
	proxyBody := "proxies:\n  - {name: InitialNode, type: direct}\n"
	ruleBody := "payload:\n  - initial.example\n"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		switch r.URL.Path {
		case "/proxy.yaml":
			_, _ = io.WriteString(w, proxyBody)
		case "/rules.yaml":
			_, _ = io.WriteString(w, ruleBody)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	_, addr, secret := startControlTestCore(t, providerRefreshConfig(server.URL+"/proxy.yaml", server.URL+"/rules.yaml"))
	base := "http://" + addr

	resp, data := controlRequest(t, http.MethodGet, base+"/providers/proxies", secret, nil)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(data), "InitialNode") {
		t.Fatalf("initial proxy provider: %s %s", resp.Status, data)
	}
	resp, data = controlRequest(t, http.MethodGet, base+"/providers/rules", secret, nil)
	var ruleView struct {
		Providers map[string]struct {
			RuleCount int `json:"ruleCount"`
		} `json:"providers"`
	}
	if resp.StatusCode != http.StatusOK || json.Unmarshal(data, &ruleView) != nil || ruleView.Providers["ruleset"].RuleCount != 1 {
		t.Fatalf("initial rule provider: %s %s", resp.Status, data)
	}

	// The provider cache was just written during startup and interval is unset.
	// A refresh must still fetch new content instead of trusting the cache.
	mu.Lock()
	proxyBody = "proxies:\n  - {name: UpdatedNode, type: direct}\n"
	ruleBody = "payload:\n  - initial.example\n  - updated.example\n"
	mu.Unlock()

	resp, data = controlRequest(t, http.MethodPost, base+"/cx/v1/providers/refresh", secret, nil)
	var result providerRefreshResponse
	if resp.StatusCode != http.StatusOK || json.Unmarshal(data, &result) != nil {
		t.Fatalf("refresh response: %s %s", resp.Status, data)
	}
	wantUpdated := []providerRef{
		{Kind: providerKindProxy, Name: "feed"},
		{Kind: providerKindRule, Name: "ruleset"},
	}
	if !reflect.DeepEqual(result.Updated, wantUpdated) || len(result.Failed) != 0 || len(result.Aborted) != 0 {
		t.Fatalf("unexpected refresh result: %+v", result)
	}
	for _, field := range []string{`"failed":[]`, `"aborted":[]`} {
		if !strings.Contains(string(data), field) {
			t.Fatalf("response arrays must be non-null: %s", data)
		}
	}

	resp, data = controlRequest(t, http.MethodGet, base+"/providers/proxies", secret, nil)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(data), "UpdatedNode") || strings.Contains(string(data), "InitialNode") {
		t.Fatalf("refreshed proxy provider: %s %s", resp.Status, data)
	}
	resp, data = controlRequest(t, http.MethodGet, base+"/providers/rules", secret, nil)
	ruleView.Providers = nil
	if resp.StatusCode != http.StatusOK || json.Unmarshal(data, &ruleView) != nil || ruleView.Providers["ruleset"].RuleCount != 2 {
		t.Fatalf("refreshed rule provider: %s %s", resp.Status, data)
	}

	// Identical content still counts as a successful refresh.
	resp, data = controlRequest(t, http.MethodPost, base+"/cx/v1/providers/refresh", secret, nil)
	result = providerRefreshResponse{}
	if resp.StatusCode != http.StatusOK || json.Unmarshal(data, &result) != nil || !reflect.DeepEqual(result.Updated, wantUpdated) || len(result.Failed) != 0 || len(result.Aborted) != 0 {
		t.Fatalf("same-content refresh: %s %s", resp.Status, data)
	}
}

func TestProviderRefreshFailureKeepsPreviousContent(t *testing.T) {
	var mu sync.Mutex
	mode := "initial"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		current := mode
		mu.Unlock()
		switch current {
		case "initial", "updated":
			_, _ = io.WriteString(w, "proxies:\n  - {name: InitialNode, type: direct}\n")
		case "status500":
			http.Error(w, "provider unavailable", http.StatusServiceUnavailable)
		case "bad":
			_, _ = io.WriteString(w, "proxies: [")
		}
	}))
	defer server.Close()
	_, addr, secret := startControlTestCore(t, fmt.Sprintf(`proxy-providers:
  feed: {type: http, url: %q}
proxy-groups:
  - {name: Example, type: select, use: [feed]}
`, server.URL+"/proxy.yaml"))
	base := "http://" + addr

	for _, tc := range []struct {
		mode   string
		reason string
	}{
		{"status500", "download"},
		{"bad", "parse"},
	} {
		mu.Lock()
		mode = tc.mode
		mu.Unlock()
		resp, data := controlRequest(t, http.MethodPost, base+"/cx/v1/providers/refresh", secret, nil)
		var result providerRefreshResponse
		if resp.StatusCode != http.StatusOK || json.Unmarshal(data, &result) != nil {
			t.Fatalf("%s response: %s %s", tc.mode, resp.Status, data)
		}
		want := []providerFailure{{Kind: providerKindProxy, Name: "feed", Reason: tc.reason}}
		if !reflect.DeepEqual(result.Failed, want) || len(result.Updated) != 0 || len(result.Aborted) != 0 {
			t.Fatalf("%s result: %+v", tc.mode, result)
		}
		if strings.Contains(string(data), server.URL) || strings.Contains(string(data), "127.0.0.1") {
			t.Fatalf("response leaked provider URL or raw error: %s", data)
		}
		resp, data = controlRequest(t, http.MethodGet, base+"/providers/proxies", secret, nil)
		if resp.StatusCode != http.StatusOK || !strings.Contains(string(data), "InitialNode") {
			t.Fatalf("%s changed previous provider content: %s %s", tc.mode, resp.Status, data)
		}
	}
}

func TestProviderRefreshRequestValidation(t *testing.T) {
	_, addr, secret := startControlTestCore(t, "")
	base := "http://" + addr

	resp, _ := controlRequest(t, http.MethodPost, base+"/cx/v1/providers/refresh", "wrong", nil)
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("unauthorized refresh: %s", resp.Status)
	}
	resp, _ = controlRequest(t, http.MethodGet, base+"/cx/v1/providers/refresh", secret, nil)
	if resp.StatusCode != http.StatusMethodNotAllowed || resp.Header.Get("Allow") != http.MethodPost {
		t.Fatalf("GET refresh: %s allow=%q", resp.Status, resp.Header.Get("Allow"))
	}
	resp, data := controlRequest(t, http.MethodPost, base+"/cx/v1/providers/refresh", secret, nil)
	var result providerRefreshResponse
	if resp.StatusCode != http.StatusOK || json.Unmarshal(data, &result) != nil ||
		len(result.Updated) != 0 || len(result.Failed) != 0 || len(result.Aborted) != 0 ||
		strings.TrimSpace(string(data)) != `{"updated":[],"failed":[],"aborted":[]}` {
		t.Fatalf("empty refresh: %s %s", resp.Status, data)
	}
	resp, _ = controlRequest(t, http.MethodPost, base+"/cx/v1/providers/refresh", secret, bytes.Repeat([]byte("x"), 64<<10+1))
	if resp.StatusCode != http.StatusRequestEntityTooLarge {
		t.Fatalf("oversized refresh body: %s", resp.Status)
	}
}

func TestProviderRefreshApplyAbortsWhenCoreLockHeld(t *testing.T) {
	var mu sync.Mutex
	proxyBody := "proxies:\n  - {name: InitialNode, type: direct}\n"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		_, _ = io.WriteString(w, proxyBody)
	}))
	defer server.Close()
	_, addr, secret := startControlTestCore(t, fmt.Sprintf(`proxy-providers:
  feed: {type: http, url: %q}
proxy-groups:
  - {name: Example, type: select, use: [feed]}
`, server.URL+"/proxy.yaml"))

	coreMu.RLock()
	snapshot := snapshotRefreshProvidersLocked()
	ctrl := currentController
	coreMu.RUnlock()
	if ctrl == nil || len(snapshot.tasks) != 1 {
		t.Fatalf("unexpected refresh snapshot: %+v", snapshot)
	}
	task := snapshot.tasks[0]
	mu.Lock()
	proxyBody = "proxies:\n  - {name: UpdatedNode, type: direct}\n"
	mu.Unlock()
	buf, err := task.read(context.Background())
	if err != nil {
		t.Fatalf("read updated content: %v", err)
	}

	coreMu.Lock()
	outcome := make(chan refreshTaskOutcome, 1)
	go func() {
		outcome <- ctrl.applyRefreshedProvider(context.Background(), context.Background(), task, buf)
	}()
	var got refreshTaskOutcome
	select {
	case got = <-outcome:
	case <-time.After(2 * time.Second):
		coreMu.Unlock()
		t.Fatal("apply blocked while coreMu write lock was held")
	}
	coreMu.Unlock()
	if got.status != "aborted" {
		t.Fatalf("apply under write lock: %+v", got)
	}
	resp, data := controlRequest(t, http.MethodGet, "http://"+addr+"/providers/proxies", secret, nil)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(data), "InitialNode") || strings.Contains(string(data), "UpdatedNode") {
		t.Fatalf("aborted apply changed provider: %s %s", resp.Status, data)
	}
}

func TestProviderRefreshCanceledByConfigMutation(t *testing.T) {
	var requests atomic.Int32
	started := make(chan struct{}, 1)
	canceled := make(chan struct{}, 1)
	release := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if requests.Add(1) == 1 {
			_, _ = io.WriteString(w, "proxies:\n  - {name: InitialNode, type: direct}\n")
			return
		}
		select {
		case started <- struct{}{}:
		default:
		}
		select {
		case <-r.Context().Done():
			select {
			case canceled <- struct{}{}:
			default:
			}
		case <-release:
			_, _ = io.WriteString(w, "proxies:\n  - {name: UpdatedNode, type: direct}\n")
		}
	}))
	defer server.Close()
	defer close(release)
	mixedPort, addr, secret := startControlTestCore(t, fmt.Sprintf(`proxy-providers:
  feed: {type: http, url: %q}
proxy-groups:
  - {name: Example, type: select, use: [feed]}
`, server.URL+"/proxy.yaml"))
	base := "http://" + addr

	refresh := asyncControlRequest(http.MethodPost, base+"/cx/v1/providers/refresh", secret, nil)
	select {
	case <-started:
	case <-time.After(2 * time.Second):
		t.Fatal("refresh did not reach provider server")
	}
	payload, _ := json.Marshal(map[string]string{"payload": fmt.Sprintf(`mixed-port: %d
mode: rule
proxy-providers:
  feed: {type: http, url: %q}
proxy-groups:
  - {name: Example, type: select, use: [feed]}
rules:
  - MATCH,Example
`, mixedPort, server.URL+"/proxy.yaml")})
	resp, data := controlRequest(t, http.MethodPut, base+"/configs", secret, payload)
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("config mutation: %s %s", resp.Status, data)
	}
	select {
	case <-canceled:
	case <-time.After(2 * time.Second):
		t.Fatal("provider download was not canceled before configuration reload")
	}
	select {
	case result := <-refresh:
		if result.err != nil || result.status != http.StatusOK {
			t.Fatalf("refresh response: status=%d err=%v body=%s", result.status, result.err, result.body)
		}
		var outcome providerRefreshResponse
		if json.Unmarshal(result.body, &outcome) != nil ||
			!reflect.DeepEqual(outcome.Aborted, []providerRef{{Kind: providerKindProxy, Name: "feed"}}) ||
			len(outcome.Updated) != 0 || len(outcome.Failed) != 0 {
			t.Fatalf("refresh outcome: %s", result.body)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("refresh did not return after mutation canceled it")
	}
	resp, data = controlRequest(t, http.MethodGet, base+"/providers/proxies", secret, nil)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(data), "InitialNode") || strings.Contains(string(data), "UpdatedNode") {
		t.Fatalf("stale refresh wrote provider cache: %s %s", resp.Status, data)
	}
}

func TestProviderRefreshSingleflight(t *testing.T) {
	var requests atomic.Int32
	started := make(chan struct{}, 1)
	release := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if requests.Add(1) == 1 {
			_, _ = io.WriteString(w, "proxies:\n  - {name: InitialNode, type: direct}\n")
			return
		}
		select {
		case started <- struct{}{}:
		default:
		}
		<-release
		_, _ = io.WriteString(w, "proxies:\n  - {name: UpdatedNode, type: direct}\n")
	}))
	defer server.Close()
	var releaseOnce sync.Once
	releaseNow := func() { releaseOnce.Do(func() { close(release) }) }
	defer releaseNow()
	_, addr, secret := startControlTestCore(t, fmt.Sprintf(`proxy-providers:
  feed: {type: http, url: %q}
proxy-groups:
  - {name: Example, type: select, use: [feed]}
`, server.URL+"/proxy.yaml"))
	target := "http://" + addr + "/cx/v1/providers/refresh"
	first := asyncControlRequest(http.MethodPost, target, secret, nil)
	second := asyncControlRequest(http.MethodPost, target, secret, nil)
	select {
	case <-started:
	case <-time.After(2 * time.Second):
		t.Fatal("refresh did not reach provider server")
	}
	time.Sleep(200 * time.Millisecond)
	releaseNow()
	for name, result := range map[string]<-chan asyncResponse{"first": first, "second": second} {
		select {
		case got := <-result:
			var outcome providerRefreshResponse
			if got.err != nil || got.status != http.StatusOK || json.Unmarshal(got.body, &outcome) != nil ||
				!reflect.DeepEqual(outcome.Updated, []providerRef{{Kind: providerKindProxy, Name: "feed"}}) {
				t.Fatalf("%s refresh: status=%d err=%v body=%s", name, got.status, got.err, got.body)
			}
		case <-time.After(2 * time.Second):
			t.Fatalf("%s refresh did not finish", name)
		}
	}
	if got := requests.Load(); got != 2 {
		t.Fatalf("provider requested %d times, want startup + one shared refresh", got)
	}
}

func TestProviderRefreshStopAllCancelsDownload(t *testing.T) {
	var requests atomic.Int32
	started := make(chan struct{}, 1)
	canceled := make(chan struct{}, 1)
	release := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if requests.Add(1) == 1 {
			_, _ = io.WriteString(w, "proxies:\n  - {name: InitialNode, type: direct}\n")
			return
		}
		select {
		case started <- struct{}{}:
		default:
		}
		select {
		case <-r.Context().Done():
			select {
			case canceled <- struct{}{}:
			default:
			}
		case <-release:
		}
	}))
	defer server.Close()
	defer close(release)
	_, addr, secret := startControlTestCore(t, fmt.Sprintf(`proxy-providers:
  feed: {type: http, url: %q}
proxy-groups:
  - {name: Example, type: select, use: [feed]}
`, server.URL+"/proxy.yaml"))
	refresh := asyncControlRequest(http.MethodPost, "http://"+addr+"/cx/v1/providers/refresh", secret, nil)
	select {
	case <-started:
	case <-time.After(2 * time.Second):
		t.Fatal("refresh did not reach provider server")
	}
	stopped := make(chan struct{})
	go func() {
		StopAll()
		close(stopped)
	}()
	select {
	case <-stopped:
	case <-time.After(2 * time.Second):
		t.Fatal("StopAll waited for provider download")
	}
	select {
	case <-canceled:
	case <-time.After(2 * time.Second):
		t.Fatal("StopAll did not cancel provider download")
	}
	select {
	case <-refresh:
	case <-time.After(2 * time.Second):
		t.Fatal("refresh handler stayed blocked after StopAll")
	}
	deadline := time.Now().Add(2 * time.Second)
	for {
		coreMu.Lock()
		pending := retiredProviderRefreshesPendingLocked()
		coreMu.Unlock()
		if !pending {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("canceled provider download did not retire")
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func TestProviderApplyReason(t *testing.T) {
	if got := providerApplyReason(&fs.PathError{Op: "write", Path: "cache", Err: fs.ErrPermission}); got != "write" {
		t.Fatalf("write error classified as %q", got)
	}
	if got := providerApplyReason(errors.New("invalid provider payload")); got != "parse" {
		t.Fatalf("parse error classified as %q", got)
	}
}
