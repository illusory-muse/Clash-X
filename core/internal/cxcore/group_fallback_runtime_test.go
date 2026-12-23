package cxcore

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"github.com/metacubex/mihomo/constant"
)

func TestProxyGroupForwarding(t *testing.T) {
	const missing = "type: file, path: ./providers/missing.yaml"
	const payload = ", payload: [{name: Available, type: direct}]"
	for _, tc := range []struct {
		name, provider, options, selected string
	}{
		{"missing", missing, "", "COMPATIBLE"},
		{"explicit-reject", missing, ", empty-fallback: REJECT", "REJECT"},
		{"mixed-case", missing, ", Empty-Fallback: REJECT", "REJECT"},
		{"explicit-direct", missing, ", empty-fallback: DIRECT", "DIRECT"},
		{"provider-payload", missing + payload, "", "Available"},
		{"healthy", "type: inline" + payload, "", "Available"},
		{"filtered", "type: inline" + payload, ", filter: '^Other$'", "COMPATIBLE"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			port, addr, secret := startControlTestCore(t, "")
			raw := fmt.Sprintf(`mixed-port: %d
mode: rule
proxy-providers: {feed: {%s}}
proxy-groups: [{name: Example, type: select, use: [feed]%s}]
rules: ['MATCH,Example']
`, port, tc.provider, tc.options)
			body, _ := json.Marshal(map[string]string{"payload": raw})
			if resp, data := controlRequest(t, "PUT", "http://"+addr+"/configs", secret, body); resp.StatusCode != 204 {
				t.Fatalf("reload: %s %s", resp.Status, data)
			}
			_, data := controlRequest(t, "GET", "http://"+addr+"/proxies", secret, nil)
			var view struct {
				Proxies map[string]struct{ Now, EmptyFallback string }
			}
			if json.Unmarshal(data, &view) != nil || view.Proxies["Example"].Now != tc.selected || view.Proxies["GLOBAL"].EmptyFallback != "COMPATIBLE" {
				t.Fatalf("unexpected group selection or built-in GLOBAL: %s", data)
			}

			// A successful SOCKS handshake alone doesn't prove that any traffic
			// reached the destination. Exercise a complete local HTTP request.
			var reached atomic.Bool
			target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				reached.Store(true)
				w.WriteHeader(http.StatusNoContent)
			}))
			defer target.Close()
			proxy := &url.URL{Scheme: "socks5", Host: fmt.Sprintf("127.0.0.1:%d", port)}
			client := http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxy), DisableKeepAlives: true}, Timeout: 3 * time.Second}
			resp, err := client.Get(target.URL)
			if resp != nil {
				resp.Body.Close()
			}
			if tc.selected == "REJECT" {
				if reached.Load() || err == nil {
					t.Fatal("empty group sent traffic to the destination")
				}
			} else if err != nil || resp.StatusCode != http.StatusNoContent || !reached.Load() {
				t.Fatalf("request through %s failed: %v", tc.selected, err)
			}
		})
	}
}

// The provider download itself matches Example. On first launch there is no
// cached node to use for this request, so it needs Mihomo's native fallback.
func TestMobileProviderColdStartThroughOwnGroup(t *testing.T) {
	feed := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintln(w, "proxies: [{name: Downloaded, type: direct}]")
	}))
	t.Cleanup(feed.Close)
	home := t.TempDir()
	constant.SetHomeDir(home)
	constant.SetConfig(filepath.Join(home, "runtime.yaml"))
	port := freePort(t)
	addr := fmt.Sprintf("127.0.0.1:%d", port)
	raw := fmt.Sprintf(`mixed-port: %d
mode: rule
proxy-providers: {feed: {type: http, url: %q}}
proxy-groups: [{name: Example, type: select, use: [feed]}]
rules: ['MATCH,Example']
`, freePort(t, port), feed.URL)
	cfg, err := ParseMobileConfig([]byte(subscriptionSnapshot+raw), addr, "test", 0)
	if err != nil {
		t.Fatal(err)
	}
	if err := ApplyMobileConfig(cfg, nil); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(StopAll)
	waitVersion(t, port, "test")
	_, data := controlRequest(t, "GET", "http://"+addr+"/proxies", "test", nil)
	var view struct {
		Proxies map[string]struct {
			Now, EmptyFallback string
			All                []string
		}
	}
	if err := json.Unmarshal(data, &view); err != nil {
		t.Fatal(err)
	}
	group := view.Proxies["Example"]
	if group.EmptyFallback != "COMPATIBLE" || group.Now != "Downloaded" || len(group.All) != 1 || group.All[0] != "Downloaded" {
		t.Fatalf("cold start failed to load the provider: %+v", group)
	}
}
