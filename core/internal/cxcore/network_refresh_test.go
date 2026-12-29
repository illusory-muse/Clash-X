package cxcore

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"testing"
	"time"

	"clashx/core/internal/netrefresh"

	"github.com/metacubex/mihomo/constant"
	"golang.org/x/net/websocket"
)

func TestNetworkChangeRunsHookAndPushesEvent(t *testing.T) {
	home := t.TempDir()
	constant.SetHomeDir(home)
	constant.SetConfig(filepath.Join(home, "runtime.yaml"))
	mixedPort := freePort(t)
	ctrlPort := freePort(t, mixedPort)
	ctrlAddr := fmt.Sprintf("127.0.0.1:%d", ctrlPort)
	data := []byte(subscriptionSnapshot + fmt.Sprintf("mixed-port: %d\nallow-lan: false\n%s\nrules:\n  - MATCH,Example\n", mixedPort, manualGroupConfig))
	cfg, err := ParseMobileConfig(data, ctrlAddr, "test-secret", 0)
	if err != nil {
		t.Fatal(err)
	}
	hooks := make(chan struct{}, 4)
	if err := ApplyMobileConfig(cfg, func() {
		select {
		case hooks <- struct{}{}:
		default:
		}
	}); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(StopAll)
	waitVersion(t, ctrlPort, "test-secret")
	base := "http://" + ctrlAddr + "/cx/v1/"
	_, snapshot := controlRequest(t, "GET", base+"snapshot", "test-secret", nil)
	var view runtimeSnapshot
	if json.Unmarshal(snapshot, &view) != nil || view.Host != "android" || view.MixedPort != mixedPort {
		t.Fatalf("unexpected mobile snapshot: %s", snapshot)
	}
	if resp, _ := controlRequest(t, "PUT", base+"runtime", "test-secret", []byte("{}")); resp.StatusCode != 403 {
		t.Fatalf("desktop command on mobile: %s", resp.Status)
	}
	// A platform hint must not rebuild the proxy group or tear down an
	// established connection that can still use the underlying network.
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Peer", r.RemoteAddr)
		w.WriteHeader(http.StatusNoContent)
	}))
	defer target.Close()
	proxy := &url.URL{Scheme: "socks5", Host: fmt.Sprintf("127.0.0.1:%d", mixedPort)}
	client := http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxy)}, Timeout: 3 * time.Second}
	defer client.CloseIdleConnections()
	peer := func() string {
		t.Helper()
		resp, err := client.Get(target.URL)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusNoContent || resp.Header.Get("Peer") == "" {
			t.Fatalf("proxy request: %s", resp.Status)
		}
		return resp.Header.Get("Peer")
	}
	originalPeer := peer()
	NotifyNetworkChanged("before-socket")
	select {
	case <-hooks:
	case <-time.After(3 * time.Second):
		t.Fatal("missing initial network refresh")
	}
	deadline := time.Now().Add(time.Second)
	for currentController.network.Revision() == 0 {
		if time.Now().After(deadline) {
			t.Fatal("network refresh did not publish its initial revision")
		}
		time.Sleep(time.Millisecond)
	}
	stream, err := websocket.Dial(
		fmt.Sprintf("ws://%s/cx/network?token=test-secret", ctrlAddr),
		"", "http://127.0.0.1/",
	)
	if err != nil {
		t.Fatal(err)
	}
	defer stream.Close()
	_ = stream.SetDeadline(time.Now().Add(3 * time.Second))
	var initial netrefresh.Event
	if err := websocket.JSON.Receive(stream, &initial); err != nil {
		t.Fatal(err)
	}
	if initial.Revision != 1 {
		t.Fatalf("initial revision = %d, want 1", initial.Revision)
	}

	NotifyNetworkChanged("test")
	if err := websocket.JSON.Receive(stream, &initial); err != nil {
		t.Fatal(err)
	}
	if initial.Revision != 2 || initial.Reason != "test" {
		t.Fatalf("network event = %+v, want revision 2 reason test", initial)
	}
	select {
	case <-hooks:
	default:
		t.Fatal("network refresh hook was not called")
	}
	_, body := controlRequest(t, "GET", "http://"+ctrlAddr+"/cx/info", "test-secret", nil)
	var info infoResponse
	if err := json.Unmarshal(body, &info); err != nil {
		t.Fatal(err)
	}
	if info.App != "clashx" || info.MixedPort != mixedPort {
		t.Fatalf("info response = %+v", info)
	}
	if got := peer(); got != originalPeer || currentController.runtime.active != cfg {
		t.Fatalf("network hint replaced the configuration or proxy connection: %s -> %s", originalPeer, got)
	}
}
