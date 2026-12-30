package cxcore

import (
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	controllerTest "github.com/metacubex/http/httptest"
	"github.com/metacubex/mihomo/constant"
)

func dialSocks5(address string, timeout time.Duration) (net.Conn, error) {
	conn, err := net.DialTimeout("tcp", address, timeout)
	if err != nil {
		return nil, err
	}
	if err := conn.SetDeadline(time.Now().Add(timeout)); err != nil {
		_ = conn.Close()
		return nil, err
	}
	if _, err := conn.Write([]byte{5, 1, 0}); err != nil {
		_ = conn.Close()
		return nil, err
	}
	var reply [2]byte
	if _, err := io.ReadFull(conn, reply[:]); err != nil {
		_ = conn.Close()
		return nil, err
	}
	if reply != [2]byte{5, 0} {
		_ = conn.Close()
		return nil, fmt.Errorf("unexpected SOCKS greeting: %x", reply)
	}
	return conn, nil
}

func socksGreeting(address string) error {
	conn, err := dialSocks5(address, time.Second)
	if err != nil {
		return err
	}
	return conn.Close()
}

func dialMixed(t *testing.T, port int) {
	t.Helper()
	if err := socksGreeting(fmt.Sprintf("127.0.0.1:%d", port)); err != nil {
		t.Fatalf("mixed listener %d: %v", port, err)
	}
}

func assertMixedBound(t *testing.T, port int) {
	t.Helper()
	ln, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", port))
	if err == nil {
		_ = ln.Close()
		t.Fatalf("mixed listener %d is not bound", port)
	}
}

func TestTelemetryStreamDoesNotBlockStopAll(t *testing.T) {
	_, ctrl, secret := startControlTestCore(t, "")
	req, err := http.NewRequest(http.MethodGet, "http://"+ctrl+"/traffic", nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Authorization", "Bearer "+secret)
	resp, err := (&http.Client{Timeout: 5 * time.Second}).Do(req)
	if err != nil {
		t.Fatalf("start traffic stream: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("traffic stream status: %d", resp.StatusCode)
	}
	if _, err := resp.Body.Read(make([]byte, 64)); err != nil {
		t.Fatalf("read first traffic sample: %v", err)
	}
	stopped := make(chan struct{})
	go func() {
		StopAll()
		close(stopped)
	}()
	select {
	case <-stopped:
	case <-time.After(3 * time.Second):
		t.Fatal("StopAll blocked on a read-only telemetry stream")
	}
}

func TestUpgradeHeaderCannotBypassConfigPreflight(t *testing.T) {
	mixedPort, ctrl, secret := startControlTestCore(t, "")
	occupied, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer occupied.Close()
	busyPort := occupied.LocalAddr().(*net.UDPAddr).Port
	body, _ := json.Marshal(map[string]int{"mixed-port": busyPort})
	for _, path := range []string{"/configs", "/configs/"} {
		req, err := http.NewRequest(http.MethodPatch, "http://"+ctrl+path, strings.NewReader(string(body)))
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Authorization", "Bearer "+secret)
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Upgrade", "websocket")
		req.Header.Set("Connection", "Upgrade")
		resp, err := (&http.Client{Timeout: 5 * time.Second}).Do(req)
		if err != nil {
			t.Fatal(err)
		}
		reply, _ := io.ReadAll(resp.Body)
		_ = resp.Body.Close()
		if resp.StatusCode != http.StatusConflict {
			t.Fatalf("PATCH %s with Upgrade: status=%d body=%s", path, resp.StatusCode, reply)
		}
		assertMixedBound(t, mixedPort)
	}
}

func TestHotReloadPreflightsOccupiedTCPAndRollsBackBindFailure(t *testing.T) {
	mixedPort, ctrl, secret := startControlTestCore(t, "mode: rule\nproxy-groups: [{name: stable, type: select, proxies: [DIRECT]}]")
	base := "http://" + ctrl
	tcpBusy, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	busyPort := tcpBusy.Addr().(*net.TCPAddr).Port
	patch, _ := json.Marshal(map[string]int{"mixed-port": busyPort})
	if resp, body := controlRequest(t, http.MethodPatch, base+"/configs", secret, patch); resp.StatusCode != http.StatusConflict {
		t.Fatalf("PATCH with occupied TCP: %d %s", resp.StatusCode, body)
	}
	_ = tcpBusy.Close()
	assertMixedBound(t, mixedPort)

	// Same-port bind move: occupy the requested loopback alias, then ensure
	// the rejected reload restores the original listener instead of dying.
	other, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.2:%d", mixedPort))
	if err != nil {
		t.Skipf("127.0.0.2 unavailable: %v", err)
	}
	defer other.Close()
	bindPatch := []byte(`{"mode":"direct","allow-lan":true,"bind-address":"127.0.0.2"}`)
	resp, body := controlRequest(t, http.MethodPatch, base+"/configs", secret, bindPatch)
	if resp.StatusCode != http.StatusConflict {
		t.Fatalf("PATCH with occupied bind address: %d %s", resp.StatusCode, body)
	}
	if !strings.Contains(string(body), "配置已恢复") {
		t.Fatalf("missing rollback notice: %s", body)
	}
	assertUnchanged := func() {
		t.Helper()
		_, data := controlRequest(t, "GET", base+"/configs", secret, nil)
		var general struct {
			Mode     string `json:"mode"`
			AllowLAN bool   `json:"allow-lan"`
		}
		if json.Unmarshal(data, &general) != nil || general.Mode != "rule" || general.AllowLAN {
			t.Fatal("failed mutation retained changed mode or bind policy")
		}
		_, data = controlRequest(t, "GET", base+"/proxies", secret, nil)
		var proxies struct {
			Proxies map[string]any `json:"proxies"`
		}
		if json.Unmarshal(data, &proxies) != nil || proxies.Proxies["stable"] == nil || proxies.Proxies["uncommitted"] != nil {
			t.Fatal("rejected mutation replaced live proxy groups")
		}
		assertMixedBound(t, mixedPort)
	}
	assertUnchanged()
	candidate := fmt.Sprintf("mixed-port: %d\nmode: direct\nallow-lan: true\nbind-address: 127.0.0.2\nproxy-groups: [{name: uncommitted, type: select, proxies: [DIRECT]}]\nrules: [\"MATCH,REJECT\"]", mixedPort)
	payload, _ := json.Marshal(map[string]string{"payload": candidate})
	if resp, _ := controlRequest(t, "PUT", base+"/configs", secret, payload); resp.StatusCode != 409 {
		t.Fatalf("PUT status = %d", resp.StatusCode)
	}
	assertUnchanged()
	dialMixed(t, mixedPort)
}

func TestPathConfigReloadPreflightsAndRefreshesExitSnapshot(t *testing.T) {
	home := t.TempDir()
	configPath := filepath.Join(home, "runtime.yaml")
	constant.SetHomeDir(home)
	constant.SetConfig(configPath)
	t.Cleanup(StopAll)
	mixedPort := freePort(t)
	ctrlPort := freePort(t, mixedPort)
	ctrl := fmt.Sprintf("127.0.0.1:%d", ctrlPort)
	writeConfig := func(port int) []byte {
		data := []byte(fmt.Sprintf("mixed-port: %d\nallow-lan: false\nrules:\n  - MATCH,DIRECT\n", port))
		if err := os.WriteFile(configPath, data, 0o600); err != nil {
			t.Fatal(err)
		}
		return data
	}
	initial := writeConfig(mixedPort)
	if err := Start(initial, ctrl, "test-secret"); err != nil {
		t.Fatal(err)
	}
	waitVersion(t, ctrlPort, "test-secret")

	occupied, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	busyPort := occupied.LocalAddr().(*net.UDPAddr).Port
	writeConfig(busyPort)
	body, _ := json.Marshal(map[string]string{"path": configPath})
	base := "http://" + ctrl
	if resp, reply := controlRequest(t, http.MethodPut, base+"/configs?force=true", "test-secret", body); resp.StatusCode != http.StatusConflict {
		t.Fatalf("path PUT with occupied UDP: %d %s", resp.StatusCode, reply)
	}
	_ = occupied.Close()
	assertMixedBound(t, mixedPort)

	nextPort := freePort(t)
	writeConfig(nextPort)
	if resp, reply := controlRequest(t, http.MethodPut, base+"/configs?force=true", "test-secret", body); resp.StatusCode != http.StatusNoContent {
		t.Fatalf("path PUT with free port: %d %s", resp.StatusCode, reply)
	}
	snap := exitProxy.Load()
	if snap == nil || snap.mixedPort != nextPort {
		t.Fatalf("exit proxy snapshot not refreshed: %+v", snap)
	}
	assertMixedBound(t, nextPort)
}

// Attempt a writer lock at the instant the real controller sends the response.
// If this fails a client that stopped reading can hold up every runtime change.
type slowSnapshotClient struct {
	*controllerTest.ResponseRecorder
	unlocked bool
}

func (w *slowSnapshotClient) Write(data []byte) (int, error) {
	if coreMu.TryLock() {
		w.unlocked = true
		coreMu.Unlock()
	}
	return w.ResponseRecorder.Write(data)
}

func TestSnapshotWritesOutsideRuntimeLock(t *testing.T) {
	_, addr, secret := startControlTestCore(t, "")
	for _, path := range []string{"/proxies", "/providers/proxies", "/connections", "/configs", "/cx/v1/snapshot", "/cx/info", "/version"} {
		req := controllerTest.NewRequest("GET", "http://"+addr+path, nil)
		req.Header.Set("Authorization", "Bearer "+secret)
		client := &slowSnapshotClient{ResponseRecorder: controllerTest.NewRecorder()}
		currentController.server.Handler.ServeHTTP(client, req)
		if !client.unlocked || client.Code != 200 || !json.Valid(client.Body.Bytes()) {
			t.Errorf("%s: status=%d unlocked=%v", path, client.Code, client.unlocked)
		}
	}
}
