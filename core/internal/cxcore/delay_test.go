package cxcore

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/metacubex/mihomo/common/utils"
	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"

	"clashx/core/internal/application"
	"clashx/core/internal/profiles"
)

const (
	delayProvider = "proxy-providers: {'office/home': {type: inline, payload: [{type: direct, name: 'node 1/2'}]}}"
	directDelay   = "/proxies/DIRECT/delay"
	providerDelay = "/providers/proxies/office%2Fhome/node%201%2F2/healthcheck"
)

func probeURL(addr, path, target string, timeout int) string {
	return fmt.Sprintf("http://%s%s?url=%s&timeout=%d&expected=204", addr, path, url.QueryEscape(target), timeout)
}

func TestDelayProbeContract(t *testing.T) {
	_, addr, secret := startControlTestCore(t, delayProvider)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	for _, path := range []string{directDelay, providerDelay} {
		u := probeURL(addr, path, server.URL, 5000)
		if resp, _ := controlRequest(t, "GET", u, "wrong", nil); resp.StatusCode != 401 {
			t.Fatalf("unauthorized %s: %s", path, resp.Status)
		}
		resp, data := controlRequest(t, "GET", u, secret, nil)
		var body struct{ Delay int }
		if resp.StatusCode != 200 || json.Unmarshal(data, &body) != nil || body.Delay < 1 {
			t.Fatalf("%s: %s %s", path, resp.Status, data)
		}
	}
	for _, tc := range []struct {
		path            string
		timeout, status int
	}{
		{"/proxies/not-found/delay", 1000, 404},
		{"/providers/proxies/missing/DIRECT/healthcheck", 1000, 404},
		{directDelay, 65536, 400},
		{directDelay, -1, 400},
		{directDelay, 0, 504},
		{"/group/GLOBAL/delay", 2147483647, 403},
		{"/group/office%2Fhome/delay/", 1000, 403},
		{"/providers/proxies/office%2Fhome/healthcheck", 1000, 403},
		{"/providers/proxies/office%2Fhome/healthcheck/", 1000, 403},
	} {
		resp, _ := controlRequest(t, "GET", probeURL(addr, tc.path, server.URL, tc.timeout), secret, nil)
		if resp.StatusCode != tc.status {
			t.Errorf("%s timeout=%d: got %s, want %d", tc.path, tc.timeout, resp.Status, tc.status)
		}
	}
}

func TestDelayProbeCancellation(t *testing.T) {
	for _, action := range []string{"stop", "reload", "disconnect"} {
		t.Run(action, func(t *testing.T) {
			checkDelayCancellation(t, action)
		})
	}
}

func checkDelayCancellation(t *testing.T, action string) {
	t.Helper()
	port, addr, secret := startControlTestCore(t, delayProvider)
	started, canceled := make(chan struct{}), make(chan struct{})
	release := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(started)
		select {
		case <-r.Context().Done():
			close(canceled)
		case <-release:
		}
	}))
	defer server.Close()
	defer close(release)

	path := directDelay
	if action == "reload" {
		path = providerDelay
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, probeURL(addr, path, server.URL, 20000), nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Authorization", "Bearer "+secret)
	finished := make(chan int, 1)
	go func() {
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			finished <- 0
			return
		}
		_, _ = io.Copy(io.Discard, resp.Body)
		resp.Body.Close()
		finished <- resp.StatusCode
	}()
	select {
	case <-started:
	case code := <-finished:
		t.Fatalf("probe did not start: %d", code)
	case <-time.After(3 * time.Second):
		t.Fatal("probe failed to reach server")
	}

	switch action {
	case "stop":
		stopped := make(chan struct{})
		go func() { StopAll(); close(stopped) }()
		select {
		case <-stopped:
		case <-time.After(3 * time.Second):
			t.Fatal("StopAll blocked on delay")
		}
	case "reload":
		payload, _ := json.Marshal(map[string]string{"payload": fmt.Sprintf("mixed-port: %d\nmode: global", port)})
		resp, data := controlRequest(t, "PUT", "http://"+addr+"/configs", secret, payload)
		if resp.StatusCode != 204 {
			t.Fatalf("reload: %s %s", resp.Status, data)
		}
		dialMixed(t, port)
	case "disconnect":
		cancel()
	}
	select {
	case <-canceled:
	case <-time.After(3 * time.Second):
		t.Fatal("outbound request still active")
	}
	select {
	case code := <-finished:
		if action == "reload" && code != 504 {
			t.Fatalf("obsolete probe returned %d", code)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("probe did not finish")
	}
}

func TestDelayProbeCapacity(t *testing.T) {
	_, addr, secret := startControlTestCore(t, "")
	for range maxDelayProbes {
		done := currentController.probes.begin(func() {})
		if done == nil {
			t.Fatal("probe capacity exhausted early")
		}
		defer done()
	}
	resp, _ := controlRequest(t, "GET", probeURL(addr, directDelay, "http://127.0.0.1", 1000), secret, nil)
	if resp.StatusCode != 429 {
		t.Fatalf("overloaded probe returned %s", resp.Status)
	}
}

type testOutbound struct {
	constant.Proxy
	probe func(context.Context) (uint16, error)
}

func (p testOutbound) URLTest(ctx context.Context, _ string, _ utils.IntRanges[uint16]) (uint16, error) {
	return p.probe(ctx)
}

func installTestOutbound(probe func(context.Context) (uint16, error)) {
	coreMu.Lock()
	defer coreMu.Unlock()
	proxies := maps.Clone(tunnel.Proxies())
	proxies["DIRECT"] = testOutbound{Proxy: proxies["DIRECT"], probe: probe}
	tunnel.UpdateProxies(proxies, tunnel.Providers())
}

func TestDelayUncooperativeOutbound(t *testing.T) {
	port, addr, secret := startControlTestCore(t, "mode: rule")
	owner := currentController
	started, release := make(chan struct{}), make(chan struct{})
	installTestOutbound(func(ctx context.Context) (uint16, error) {
		close(started)
		<-ctx.Done()
		// Simulate a dialer still accessing process globals after cancellation.
		for {
			select {
			case <-release:
				return 1, nil
			case <-time.After(time.Millisecond):
				if tunnel.Proxies()["DIRECT"] == nil || resolver.DisableIPv6 != !owner.runtime.active.General.IPv6 {
					t.Error("resolver or proxy state changed during a pending dial")
					return 0, errDelayBusy
				}
			}
		}
	})
	finish := sync.OnceFunc(func() { close(release) })
	defer finish()
	result := make(chan int, 1)
	go func() {
		req, _ := http.NewRequest("GET", probeURL(addr, directDelay, "http://127.0.0.1", 20000), nil)
		req.Header.Set("Authorization", "Bearer "+secret)
		resp, err := (&http.Client{Timeout: 5 * time.Second}).Do(req)
		if err != nil {
			result <- 0
			return
		}
		resp.Body.Close()
		result <- resp.StatusCode
	}()
	select {
	case <-started:
	case <-time.After(2 * time.Second):
		t.Fatal("probe did not start")
	}
	// The command must fail before even parsing the new resolver settings.
	candidate := "mode: direct\nipv6: false"
	cmd := application.Command{SessionID: owner.control.SessionID, ID: "test_command_1234", Expected: new(uint64), Payload: &candidate}
	body, _ := json.Marshal(cmd)
	base := "http://" + addr
	began := time.Now()
	resp, data := controlRequest(t, "PUT", base+"/cx/v1/runtime", secret, body)
	if resp.StatusCode != 409 || time.Since(began) > 2*time.Second {
		t.Fatalf("reload failed to reject promptly: %s %s", resp.Status, data)
	}
	select {
	case status := <-result:
		if status != 504 {
			t.Fatalf("canceled probe returned %d", status)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("controller waited on an uncooperative adapter")
	}
	resp, data = controlRequest(t, "GET", base+"/cx/v1/snapshot", secret, nil)
	var view runtimeSnapshot
	if resp.StatusCode != 200 || json.Unmarshal(data, &view) != nil || view.Mode != "rule" ||
		view.RecoveryRequired || view.Last == nil || view.Last.ID != cmd.ID || view.Last.Outcome != "rejected" {
		t.Fatalf("failed reload lost the previous state: %s %s", resp.Status, data)
	}
	dialMixed(t, port)
	stopped := make(chan bool, 1)
	go func() { stopped <- StopForRestart() }()
	select {
	case reusable := <-stopped:
		if reusable {
			t.Fatal("engine reported safe process reuse with a stuck outbound")
		}
	case <-time.After(2 * time.Second):
		t.Fatal("shutdown waited on an uncooperative adapter")
	}
	if err := probePort(fmt.Sprintf("127.0.0.1:%d", port), true); err != nil {
		t.Fatalf("shutdown left an open listener: %v", err)
	}
	if err := Start([]byte(candidate), addr, secret); !errors.Is(err, errDelayBusy) {
		t.Fatalf("new session raced the previous outbound: %v", err)
	}
	if _, err := ParseMobileConfig([]byte(localSnapshot+candidate), addr, secret, 0); !errors.Is(err, errDelayBusy) {
		t.Fatalf("mobile parsing raced the previous outbound: %v", err)
	}
	finish()
	select {
	case <-owner.probes.drained:
	case <-time.After(2 * time.Second):
		t.Fatal("outbound slot did not drain")
	}
	cfg, err := ParseMobileConfig([]byte(localSnapshot+candidate), addr, secret, 0)
	if err != nil {
		t.Fatal(err)
	}
	if err := ApplyMobileConfig(cfg, nil); err != nil {
		t.Fatalf("restart after outbound exit failed: %v", err)
	}
	if !StopForRestart() {
		t.Fatal("clean engine stop should permit process reuse")
	}
}

func TestDelayPanicReleasesSlot(t *testing.T) {
	_, addr, secret := startControlTestCore(t, "")
	installTestOutbound(func(context.Context) (uint16, error) { panic("private adapter error") })
	for range maxDelayProbes + 1 {
		resp, _ := controlRequest(t, "GET", probeURL(addr, directDelay, "http://127.0.0.1", 1000), secret, nil)
		if resp.StatusCode != 503 {
			t.Fatalf("panicking probe returned %s", resp.Status)
		}
	}
}

func TestDelayBusyHostReload(t *testing.T) {
	for _, host := range []string{"web", "mobile", "legacy"} {
		t.Run(host, func(t *testing.T) {
			home := t.TempDir()
			path := filepath.Join(home, "runtime.yaml")
			constant.SetHomeDir(home)
			constant.SetConfig(path)
			addr := fmt.Sprintf("127.0.0.1:%d", freePort(t))
			t.Cleanup(StopAll)
			const initial = "mode: rule"
			candidate := "mode: direct"
			var reload func(busy bool)
			switch host {
			case "web":
				s, err := OpenWebProfiles(home, false, nil)
				if err != nil {
					t.Fatal(err)
				}
				if err = s.Start([]byte(initial), addr, "secret"); err != nil {
					t.Fatal(err)
				}
				reload = func(busy bool) {
					status, msg := s.put(profiles.Change{Revision: "0", ActiveID: new(string), Payload: &candidate})
					if busy && (status != 409 || msg != errDelayBusy.Error() || s.state.Revision != "0" || s.liveYAML != initial) ||
						!busy && status != 200 {
						t.Fatalf("web reload: %d %s", status, msg)
					}
				}
			case "mobile":
				cfg, err := ParseMobileConfig([]byte(localSnapshot+initial), addr, "secret", 0)
				if err != nil {
					t.Fatal(err)
				}
				if err = ApplyMobileConfig(cfg, nil); err != nil {
					t.Fatal(err)
				}
				if err = os.WriteFile(path, []byte(localSnapshot+candidate), 0600); err != nil {
					t.Fatal(err)
				}
				reload = func(busy bool) {
					err := ReloadMobileConfig(path)
					if busy && !errors.Is(err, ErrMobileReloadRejected) || !busy && err != nil {
						t.Fatalf("mobile reload: %v", err)
					}
				}
			case "legacy":
				if err := Start([]byte(initial), addr, "secret"); err != nil {
					t.Fatal(err)
				}
				reload = func(busy bool) {
					body, _ := json.Marshal(map[string]string{"payload": candidate})
					resp, data := controlRequest(t, "PUT", "http://"+addr+"/configs", "secret", body)
					if busy && resp.StatusCode != 409 || !busy && resp.StatusCode != 204 {
						t.Fatalf("legacy reload: %s %s", resp.Status, data)
					}
				}
			}
			done := sync.OnceFunc(currentController.probes.begin(func() {}))
			defer done()
			reload(true)
			if tunnel.Mode() != tunnel.Rule {
				t.Fatal("blocked reload changed the routing mode")
			}
			done()
			reload(false)
			if tunnel.Mode() != tunnel.Direct {
				t.Fatal("retry after probe completion did not apply the new mode")
			}
		})
	}
}
