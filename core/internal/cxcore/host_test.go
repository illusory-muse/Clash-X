//go:build cx_fake

package cxcore

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
	"testing"
	"time"
)

func freePort(t *testing.T, reserved ...int) int {
	t.Helper()
	for {
		ln, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		port := ln.Addr().(*net.TCPAddr).Port
		_ = ln.Close()
		used := false
		for _, other := range reserved {
			if port == other {
				used = true
			}
		}
		if !used {
			return port
		}
	}
}

func startControlTestCore(t *testing.T, extra string, reserved ...int) (int, string, string) {
	t.Helper()
	restore := SetEngineFactory(FakeEngineFactory())
	t.Cleanup(restore)
	SetHome(t.TempDir())
	t.Cleanup(StopAll)
	mixedPort := freePort(t, reserved...)
	ctrlPort := freePort(t, append(reserved, mixedPort)...)
	ctrl := fmt.Sprintf("127.0.0.1:%d", ctrlPort)
	data := []byte(fmt.Sprintf("mixed-port: %d\nallow-lan: false\n%s\nrules:\n  - MATCH,DIRECT\n", mixedPort, extra))
	if err := Start(data, ctrl, "test-secret"); err != nil {
		t.Fatal(err)
	}
	return mixedPort, ctrl, "test-secret"
}

func controlRequest(t *testing.T, method, url, secret string, body []byte) (*http.Response, []byte) {
	t.Helper()
	req, err := http.NewRequest(method, url, bytes.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Authorization", "Bearer "+secret)
	req.Header.Set("Content-Type", "application/json")
	resp, err := (&http.Client{Timeout: 10 * time.Second}).Do(req)
	if err != nil {
		t.Fatal(err)
	}
	payload, _ := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	return resp, payload
}

func dialMixed(t *testing.T, port int) {
	t.Helper()
	conn, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", port), 3*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	_ = conn.Close()
}

func TestStartRejectsEmptySecret(t *testing.T) {
	SetHome(t.TempDir())
	if err := Start([]byte("mixed-port: 7890\n"), "127.0.0.1:0", ""); err == nil {
		t.Fatal("empty secret accepted")
	}
}

func TestHostProxiesStandardAPIAndRejectsEngineProfile(t *testing.T) {
	port, addr, secret := startControlTestCore(t,
		"proxy-groups: [{name: PROXY, type: select, proxies: [DIRECT]}]")
	base := "http://" + addr
	if resp, data := controlRequest(t, http.MethodGet, base+"/version", secret, nil); resp.StatusCode != 200 ||
		!strings.Contains(string(data), ConcordVersion) {
		t.Fatalf("version: %s %s", resp.Status, data)
	}
	if resp, _ := controlRequest(t, http.MethodGet, base+"/proxies", "wrong", nil); resp.StatusCode != 401 {
		t.Fatalf("unauthorized proxies: %s", resp.Status)
	}
	if resp, data := controlRequest(t, http.MethodGet, base+"/proxies/PROXY", secret, nil); resp.StatusCode != 200 ||
		!strings.Contains(string(data), `"Selector"`) {
		t.Fatalf("proxy group: %s %s", resp.Status, data)
	}
	if resp, _ := controlRequest(t, http.MethodPut, base+"/proxies/PROXY", secret,
		[]byte(`{"name":"DIRECT"}`)); resp.StatusCode != 204 {
		t.Fatalf("select: %s", resp.Status)
	}
	if resp, _ := controlRequest(t, http.MethodPut, base+"/proxies/DIRECT", secret,
		[]byte(`{"name":"DIRECT"}`)); resp.StatusCode != 403 {
		t.Fatalf("select non-group: %s", resp.Status)
	}
	if resp, _ := controlRequest(t, http.MethodGet, base+"/proxies/DIRECT/delay?timeout=1000", secret, nil); resp.StatusCode != 200 {
		t.Fatalf("leaf delay: %s", resp.Status)
	}
	if resp, _ := controlRequest(t, http.MethodGet, base+"/proxies/PROXY/delay?timeout=1000", secret, nil); resp.StatusCode != 403 {
		t.Fatalf("group delay: %s", resp.Status)
	}
	// A profile concord refuses leaves the running configuration in place.
	payload := fmt.Sprintf("mixed-port: %d\n# reject-me\nrules: [\"MATCH,DIRECT\"]\n", port)
	body, _ := json.Marshal(map[string]string{"payload": payload})
	if resp, _ := controlRequest(t, http.MethodPut, base+"/configs", secret, body); resp.StatusCode == 204 {
		t.Fatal("rejected profile was applied")
	}
	dialMixed(t, port)
	if resp, data := controlRequest(t, http.MethodGet, base+"/cx/v1/snapshot", secret, nil); resp.StatusCode != 200 ||
		strings.Contains(string(data), `"recoveryRequired":true`) {
		t.Fatalf("snapshot after rejection: %s %s", resp.Status, data)
	}
}

func TestHotReloadPreflightsOccupiedPort(t *testing.T) {
	_, addr, secret := startControlTestCore(t, "mode: rule")
	occupied, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer occupied.Close()
	port := occupied.Addr().(*net.TCPAddr).Port
	payload := fmt.Sprintf("mixed-port: %d\nrules: [\"MATCH,DIRECT\"]\n", port)
	body, _ := json.Marshal(map[string]string{"payload": payload})
	resp, _ := controlRequest(t, http.MethodPut, "http://"+addr+"/configs", secret, body)
	if resp.StatusCode != 409 {
		t.Fatalf("occupied port reload: %s, want 409", resp.Status)
	}
}

func TestCoreCanRestartInSameProcess(t *testing.T) {
	_, addr, secret := startControlTestCore(t, "mode: rule")
	if resp, _ := controlRequest(t, http.MethodGet, "http://"+addr+"/version", secret, nil); resp.StatusCode != 200 {
		t.Fatal(resp.Status)
	}
	StopAll()
	// A second start in the same process (Android VPN toggle) must work.
	mixedPort := freePort(t)
	ctrlPort := freePort(t, mixedPort)
	ctrl := fmt.Sprintf("127.0.0.1:%d", ctrlPort)
	data := []byte(fmt.Sprintf("mixed-port: %d\nrules: [\"MATCH,DIRECT\"]\n", mixedPort))
	if err := Start(data, ctrl, secret); err != nil {
		t.Fatal(err)
	}
	if resp, _ := controlRequest(t, http.MethodGet, "http://"+ctrl+"/cx/v1/snapshot", secret, nil); resp.StatusCode != 200 {
		t.Fatal(resp.Status)
	}
}

func TestNetworkChangePushesEvent(t *testing.T) {
	_, addr, secret := startControlTestCore(t, "mode: rule")
	conn, err := net.DialTimeout("tcp", addr, 3*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	fmt.Fprintf(conn, "GET /cx/network?token=%s HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n", secret, addr)
	reader := bufio.NewReader(conn)
	status, err := reader.ReadString('\n')
	if err != nil || !strings.Contains(status, "101") {
		t.Fatalf("upgrade: %q %v", status, err)
	}
	for {
		line, err := reader.ReadString('\n')
		if err != nil || line == "\r\n" {
			break
		}
	}
	NotifyNetworkChanged("android")
	_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	var received []byte
	frame := make([]byte, 256)
	for !strings.Contains(string(received), "revision") {
		n, err := reader.Read(frame)
		if err != nil {
			t.Fatalf("no network frame: %v (%q)", err, received)
		}
		received = append(received, frame[:n]...)
	}
}

func TestModeEndpoint(t *testing.T) {
	_, addr, secret := startControlTestCore(t, "mode: rule")
	resp, data := controlRequest(t, http.MethodPost, "http://"+addr+"/cx/mode", secret,
		[]byte(`{"mode":"direct"}`))
	if resp.StatusCode != 200 || !strings.Contains(string(data), `"direct"`) {
		t.Fatalf("mode: %s %s", resp.Status, data)
	}
	resp, _ = controlRequest(t, http.MethodPost, "http://"+addr+"/cx/mode", secret,
		[]byte(`{"mode":"nope"}`))
	if resp.StatusCode != 400 {
		t.Fatalf("invalid mode: %s", resp.Status)
	}
	resp, data = controlRequest(t, http.MethodGet, "http://"+addr+"/cx/v1/snapshot", secret, nil)
	if resp.StatusCode != 200 || !strings.Contains(string(data), `"mode":"direct"`) {
		t.Fatalf("snapshot mode: %s %s", resp.Status, data)
	}
}
