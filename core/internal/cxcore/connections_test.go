//go:build cx_fake

package cxcore

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"
)

// Fork equivalents of upstream's connections/probe/provider-refresh
// tests, exercised against the fake concord engine: the host must
// close stale connections and drive probe/refresh through concord's
// REST surface with upstream's response shapes.

func fakeEngineState(t *testing.T) *fakeEngine {
	t.Helper()
	coreMu.RLock()
	defer coreMu.RUnlock()
	engine, ok := currentController.runtime.engine.(*fakeEngine)
	if !ok {
		t.Fatal("current engine is not the fake")
	}
	return engine
}

func TestGroupSelectionClosesOnlyMatchingConnections(t *testing.T) {
	_, addr, secret := startControlTestCore(t, `
proxies:
  - {name: NodeA, type: socks5, server: 127.0.0.1, port: 1080}
  - {name: NodeB, type: socks5, server: 127.0.0.1, port: 1081}
proxy-groups:
  - {name: G1, type: select, proxies: [NodeA, NodeB]}
  - {name: G2, type: select, proxies: [DIRECT]}
`)
	base := "http://" + addr
	resp, _ := controlRequest(t, http.MethodPut, base+"/proxies/G1", secret,
		[]byte(`{"name":"NodeB"}`))
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("select: %s", resp.Status)
	}
	engine := fakeEngineState(t)
	engine.mu.Lock()
	defer engine.mu.Unlock()
	if len(engine.closedIDs) != 1 || engine.closedIDs[0] != "conn-G1" {
		t.Fatalf("closed IDs = %v, want [conn-G1]", engine.closedIDs)
	}
	if engine.closedAll != 0 {
		t.Fatalf("closedAll = %d, want 0", engine.closedAll)
	}
}

func TestModeChangeClosesAllConnections(t *testing.T) {
	_, addr, secret := startControlTestCore(t, "mode: rule\nproxy-groups: [{name: G1, type: select, proxies: [DIRECT]}]")
	base := "http://" + addr
	resp, _ := controlRequest(t, http.MethodPatch, base+"/configs", secret,
		[]byte(`{"mode":"global"}`))
	if resp.StatusCode >= 300 {
		t.Fatalf("patch mode: %s", resp.Status)
	}
	engine := fakeEngineState(t)
	engine.mu.Lock()
	defer engine.mu.Unlock()
	if engine.closedAll != 1 {
		t.Fatalf("closedAll = %d, want 1", engine.closedAll)
	}
}

func TestProbeJobNestedGroupAndLoadBalance(t *testing.T) {
	_, addr, secret := startControlTestCore(t, `
proxies:
  - {name: NodeA, type: socks5, server: 127.0.0.1, port: 1080}
  - {name: NodeB, type: socks5, server: 127.0.0.1, port: 1081}
proxy-groups:
  - {name: Inner, type: select, proxies: [NodeA, NodeB]}
  - {name: Outer, type: select, proxies: [Inner, DIRECT]}
  - {name: LB, type: load-balance, proxies: [NodeA, NodeB]}
`)
	base := "http://" + addr
	for _, group := range []string{"Outer", "LB"} {
		resp, data := controlRequest(t, http.MethodPost, base+"/cx/v1/probes", secret,
			[]byte(`{"group":"`+group+`"}`))
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("start probe %s: %s %s", group, resp.Status, data)
		}
		var view probeJobView
		if json.Unmarshal(data, &view) != nil || view.ID == "" {
			t.Fatalf("probe view: %s", data)
		}
		deadline := time.Now().Add(5 * time.Second)
		for view.State == "running" && time.Now().Before(deadline) {
			time.Sleep(20 * time.Millisecond)
			resp, data = controlRequest(t, http.MethodGet, base+"/cx/v1/probes/"+view.ID, secret, nil)
			if resp.StatusCode != http.StatusOK || json.Unmarshal(data, &view) != nil {
				t.Fatalf("poll probe: %s %s", resp.Status, data)
			}
		}
		if view.State != "done" {
			t.Fatalf("probe %s state = %s (%+v)", group, view.State, view)
		}
		for _, leaf := range view.Leaves {
			if leaf.Outcome != "ok" || leaf.Delay <= 0 {
				t.Fatalf("probe %s leaf %+v", group, leaf)
			}
		}
	}
}

func TestProbeJobValidation(t *testing.T) {
	_, addr, secret := startControlTestCore(t,
		"proxy-groups: [{name: G1, type: select, proxies: [DIRECT]}]")
	base := "http://" + addr
	if resp, _ := controlRequest(t, http.MethodGet, base+"/cx/v1/probes", secret, nil); resp.StatusCode != http.StatusMethodNotAllowed {
		t.Fatalf("GET probes: %s", resp.Status)
	}
	if resp, _ := controlRequest(t, http.MethodPost, base+"/cx/v1/probes", secret,
		[]byte(`{"group":"missing"}`)); resp.StatusCode != http.StatusNotFound {
		t.Fatalf("missing group: %s", resp.Status)
	}
	if resp, _ := controlRequest(t, http.MethodPost, base+"/cx/v1/probes", secret,
		[]byte(`{"group":"DIRECT"}`)); resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("non-group: %s", resp.Status)
	}
	if resp, _ := controlRequest(t, http.MethodPost, base+"/cx/v1/probes", secret,
		[]byte(`{"group":"G1","timeout":70000}`)); resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("bad timeout: %s", resp.Status)
	}
	if resp, _ := controlRequest(t, http.MethodGet, base+"/cx/v1/probes/nope", secret, nil); resp.StatusCode != http.StatusNotFound {
		t.Fatalf("unknown job: %s", resp.Status)
	}
}

func TestProviderRefreshUpdatesHTTPProviders(t *testing.T) {
	_, addr, secret := startControlTestCore(t, `
proxy-providers:
  sub: {type: http, url: "https://example.com/sub.yaml", path: ./providers/sub.yaml}
  local: {type: file, path: ./providers/local.yaml}
rule-providers:
  rules: {type: http, behavior: classical, url: "https://example.com/rules.yaml", path: ./providers/rules.yaml}
proxy-groups:
  - {name: G1, type: select, use: [sub]}
`)
	base := "http://" + addr
	resp, data := controlRequest(t, http.MethodPost, base+"/cx/v1/providers/refresh", secret, nil)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("refresh: %s %s", resp.Status, data)
	}
	var result providerRefreshResponse
	if json.Unmarshal(data, &result) != nil {
		t.Fatalf("refresh body: %s", data)
	}
	if len(result.Updated) != 2 || len(result.Failed) != 0 || len(result.Aborted) != 0 {
		t.Fatalf("refresh result %+v", result)
	}
	engine := fakeEngineState(t)
	engine.mu.Lock()
	defer engine.mu.Unlock()
	joined := strings.Join(engine.refreshed, " ")
	if !strings.Contains(joined, "/providers/proxies/sub") ||
		!strings.Contains(joined, "/providers/rules/rules") ||
		strings.Contains(joined, "local") {
		t.Fatalf("refreshed = %v", engine.refreshed)
	}
}

func TestProviderRefreshValidation(t *testing.T) {
	_, addr, secret := startControlTestCore(t,
		"proxy-groups: [{name: G1, type: select, proxies: [DIRECT]}]")
	base := "http://" + addr
	if resp, _ := controlRequest(t, http.MethodGet, base+"/cx/v1/providers/refresh", secret, nil); resp.StatusCode != http.StatusMethodNotAllowed {
		t.Fatalf("GET refresh: %s", resp.Status)
	}
	if resp, _ := controlRequest(t, http.MethodPost, base+"/cx/v1/providers/refresh", "wrong", nil); resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("unauthorized refresh: %s", resp.Status)
	}
	resp, data := controlRequest(t, http.MethodPost, base+"/cx/v1/providers/refresh", secret, nil)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(data), `"updated":[]`) {
		t.Fatalf("empty refresh: %s %s", resp.Status, data)
	}
}
