package cxcore

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/constant"
)

func startControlTestCore(t *testing.T, extra string) (int, string, string) {
	t.Helper()
	home := t.TempDir()
	constant.SetHomeDir(home)
	constant.SetConfig(filepath.Join(home, "runtime.yaml"))
	t.Cleanup(StopAll)
	mixedPort := freePort(t)
	ctrlPort := freePort(t)
	ctrl := fmt.Sprintf("127.0.0.1:%d", ctrlPort)
	data := []byte(fmt.Sprintf("mixed-port: %d\nallow-lan: false\n%s\nrules:\n  - MATCH,DIRECT\n", mixedPort, extra))
	if err := Start(data, ctrl, "test-secret"); err != nil {
		t.Fatal(err)
	}
	waitVersion(t, ctrlPort, "test-secret")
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

func TestStartRejectsEmptySecret(t *testing.T) {
	port := freePort(t)
	err := Start([]byte(fmt.Sprintf("mixed-port: %d\nrules:\n  - MATCH,DIRECT\n", freePort(t))), fmt.Sprintf("127.0.0.1:%d", port), " ")
	if err == nil || !strings.Contains(err.Error(), "密钥") {
		t.Fatalf("expected empty-secret rejection, got %v", err)
	}
	if currentController != nil {
		t.Fatal("empty secret left a live controller")
	}
}

func TestHotReloadPreflightsOccupiedUDP(t *testing.T) {
	mixedPort, ctrl, secret := startControlTestCore(t, "")
	occupied, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer occupied.Close()
	busyPort := occupied.LocalAddr().(*net.UDPAddr).Port
	base := "http://" + ctrl
	payload, _ := json.Marshal(map[string]string{
		"payload": fmt.Sprintf("mixed-port: %d\nallow-lan: false\nrules:\n  - MATCH,DIRECT\n", busyPort),
	})
	if resp, body := controlRequest(t, http.MethodPut, base+"/configs?force=true", secret, payload); resp.StatusCode != http.StatusConflict {
		t.Fatalf("PUT with occupied UDP: %d %s", resp.StatusCode, body)
	}
	patch, _ := json.Marshal(map[string]int{"mixed-port": busyPort})
	if resp, body := controlRequest(t, http.MethodPatch, base+"/configs", secret, patch); resp.StatusCode != http.StatusConflict {
		t.Fatalf("PATCH with occupied UDP: %d %s", resp.StatusCode, body)
	}
	conn, err := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", mixedPort), time.Second)
	if err != nil {
		t.Fatalf("old mixed listener was disturbed by rejected reload: %v", err)
	}
	_ = conn.Close()
	_ = occupied.Close()
	newPort := freePort(t)
	next, _ := json.Marshal(map[string]int{"mixed-port": newPort})
	if resp, body := controlRequest(t, http.MethodPatch, base+"/configs", secret, next); resp.StatusCode != http.StatusNoContent {
		t.Fatalf("PATCH with free port: %d %s", resp.StatusCode, body)
	}
	conn, err = net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", newPort), time.Second)
	if err != nil {
		t.Fatalf("new mixed listener not reachable: %v", err)
	}
	_ = conn.Close()
}

func TestStopAllDoesNotWaitForIncompleteConfigBody(t *testing.T) {
	_, ctrl, secret := startControlTestCore(t, "")
	conn, err := net.DialTimeout("tcp4", ctrl, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(4 * time.Second))
	// 100 Continue proves the handler has begun reading the unfinished body.
	_, err = fmt.Fprintf(conn, "PUT /configs HTTP/1.1\r\nHost: %s\r\nAuthorization: Bearer %s\r\nExpect: 100-continue\r\nContent-Length: 128\r\n\r\n", ctrl, secret)
	if err != nil {
		t.Fatal(err)
	}
	line, err := bufio.NewReader(conn).ReadString('\n')
	if err != nil || !strings.Contains(line, "100 Continue") {
		t.Fatalf("body not requested: %q %v", line, err)
	}
	stopped := make(chan struct{})
	go func() { StopAll(); close(stopped) }()
	select {
	case <-stopped:
	case <-time.After(2 * time.Second):
		t.Fatal("incomplete request blocked shutdown")
	}
	probe, err := net.Listen("tcp4", ctrl)
	if err != nil {
		t.Fatalf("controller port still bound: %v", err)
	}
	_ = probe.Close()
}
