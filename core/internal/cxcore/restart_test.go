package cxcore

import (
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/metacubex/mihomo/constant"
	"golang.org/x/net/websocket"
)

func freePort(t *testing.T, reserved ...int) int {
	t.Helper()
	for range 16 {
		l, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		udp, err := net.ListenPacket("udp4", l.Addr().String())
		_ = l.Close()
		if err == nil {
			_ = udp.Close()
			port := l.Addr().(*net.TCPAddr).Port
			if !slices.Contains(reserved, port) {
				return port
			}
		}
	}
	t.Fatal("could not allocate a TCP+UDP test port")
	return 0
}

func getVersion(port int, secret string) (string, error) {
	req, err := http.NewRequest(http.MethodGet, fmt.Sprintf("http://127.0.0.1:%d/version", port), nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("Authorization", "Bearer "+secret)
	client := &http.Client{Timeout: 800 * time.Millisecond}
	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("status %d", resp.StatusCode)
	}
	var out struct {
		Version string `json:"version"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		return "", err
	}
	return out.Version, nil
}

func waitVersion(t *testing.T, port int, secret string) string {
	t.Helper()
	deadline := time.Now().Add(8 * time.Second)
	for time.Now().Before(deadline) {
		if v, err := getVersion(port, secret); err == nil && v != "" {
			return v
		}
		time.Sleep(100 * time.Millisecond)
	}
	t.Fatalf("controller on port %d did not become ready", port)
	return ""
}

func TestCoreCanRestartInSameProcess(t *testing.T) {
	home := t.TempDir()
	config := filepath.Join(home, "runtime.yaml")
	mixedPort := freePort(t)
	content := fmt.Sprintf("mixed-port: %d\nmode: rule\nlog-level: info\nrules:\n  - MATCH,DIRECT\n", mixedPort)
	if err := os.WriteFile(config, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
	constant.SetHomeDir(home)
	constant.SetConfig(config)
	port := freePort(t, mixedPort)
	for round := 1; round <= 3; round++ {
		secret := fmt.Sprintf("secret-%d", round)
		raw, err := os.ReadFile(config)
		if err != nil {
			t.Fatal(err)
		}
		if err := Start(raw, fmt.Sprintf("127.0.0.1:%d", port), secret); err != nil {
			t.Fatalf("round %d: parse failed: %v", round, err)
		}
		if v := waitVersion(t, port, secret); v == "" {
			t.Fatalf("round %d: empty version", round)
		}
		if _, err := getVersion(port, "invalid"); err == nil {
			t.Fatal("controller accepted an invalid secret")
		}
		stream, err := websocket.Dial(fmt.Sprintf("ws://127.0.0.1:%d/traffic?token=%s", port, secret), "", "http://127.0.0.1/")
		if err != nil {
			t.Fatal(err)
		}
		StopAll()
		if err := stream.SetReadDeadline(time.Now().Add(2 * time.Second)); err != nil {
			t.Fatal(err)
		}
		_, readErr := stream.Read(make([]byte, 512))
		_ = stream.Close()
		if readErr == nil || os.IsTimeout(readErr) {
			t.Fatalf("round %d: old traffic socket did not close: %v", round, readErr)
		}
		if _, err := getVersion(port, secret); err == nil {
			t.Fatalf("round %d: controller still reachable after StopAll", round)
		}
	}
}
