package cxcore

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"testing"
	"time"

	"github.com/metacubex/mihomo/tunnel"

	"clashx/core/internal/profiles"
)

func startTCPEcho(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = ln.Close() })
	go func() {
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				_, _ = io.Copy(conn, conn)
			}(conn)
		}
	}()
	return ln.Addr().(*net.TCPAddr).Port
}

func dialMixedTarget(t *testing.T, mixed, target int) net.Conn {
	t.Helper()
	conn, err := dialSocks5(fmt.Sprintf("127.0.0.1:%d", mixed), 3*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	request := []byte{5, 1, 0, 1, 127, 0, 0, 1, byte(target >> 8), byte(target)}
	if _, err := conn.Write(request); err != nil {
		t.Fatal(err)
	}
	var reply [10]byte
	if _, err := io.ReadFull(conn, reply[:]); err != nil || reply[0] != 5 || reply[1] != 0 {
		t.Fatalf("SOCKS connect: %x %v", reply, err)
	}
	if _, err := conn.Write([]byte("ping")); err != nil {
		t.Fatal(err)
	}
	buf := make([]byte, 4)
	if _, err := io.ReadFull(conn, buf); err != nil || string(buf) != "ping" {
		t.Fatalf("echo: %q %v", buf, err)
	}
	if err := conn.SetDeadline(time.Time{}); err != nil {
		t.Fatal(err)
	}
	return conn
}

func connectionChains(t *testing.T, addr, secret string) map[string][]string {
	t.Helper()
	resp, body := controlRequest(t, http.MethodGet, "http://"+addr+"/connections", secret, nil)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("connections: %s %s", resp.Status, body)
	}
	var snapshot struct {
		Connections []struct {
			ID     string   `json:"id"`
			Chains []string `json:"chains"`
		} `json:"connections"`
	}
	if err := json.Unmarshal(body, &snapshot); err != nil {
		t.Fatal(err)
	}
	chains := make(map[string][]string, len(snapshot.Connections))
	for _, conn := range snapshot.Connections {
		chains[conn.ID] = conn.Chains
	}
	return chains
}

func waitConnectionCount(t *testing.T, addr, secret string, want int) map[string][]string {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for {
		chains := connectionChains(t, addr, secret)
		if len(chains) == want {
			return chains
		}
		if time.Now().After(deadline) {
			t.Fatalf("connections = %d, want %d: %v", len(chains), want, chains)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func expectConnectionOpen(t *testing.T, conn net.Conn) {
	t.Helper()
	if err := conn.SetDeadline(time.Now().Add(2 * time.Second)); err != nil {
		t.Fatal(err)
	}
	if _, err := conn.Write([]byte("pong")); err != nil {
		t.Fatalf("write open connection: %v", err)
	}
	buf := make([]byte, 4)
	if _, err := io.ReadFull(conn, buf); err != nil || string(buf) != "pong" {
		t.Fatalf("read open connection: %q %v", buf, err)
	}
	if err := conn.SetDeadline(time.Time{}); err != nil {
		t.Fatal(err)
	}
}

func expectConnectionClosed(t *testing.T, conn net.Conn) {
	t.Helper()
	if err := conn.SetReadDeadline(time.Now().Add(2 * time.Second)); err != nil {
		t.Fatal(err)
	}
	_, _ = conn.Write([]byte("pong"))
	buf := make([]byte, 4)
	_, err := conn.Read(buf)
	if err == nil {
		t.Fatal("connection remained open")
	}
	if os.IsTimeout(err) {
		t.Fatalf("connection close timed out: %v", err)
	}
}

func TestGroupSelectionClosesOnlyMatchingConnections(t *testing.T) {
	p1, p2, p3, pDirect := startTCPEcho(t), startTCPEcho(t), startTCPEcho(t), startTCPEcho(t)
	config := fmt.Sprintf(`profile: {store-selected: false}
proxy-groups:
  - {name: G1, type: select, proxies: [DIRECT, REJECT]}
  - {name: G2, type: select, proxies: [DIRECT, REJECT]}
  - {name: G3, type: select, proxies: [DIRECT, REJECT]}
rules:
  - DST-PORT,%d,G1
  - DST-PORT,%d,G2
  - DST-PORT,%d,G3
  - DST-PORT,%d,DIRECT
  - MATCH,DIRECT`, p1, p2, p3, pDirect)
	mixed, ctrl, secret := startTestCore(t, "mode: rule\n"+config)
	c1 := dialMixedTarget(t, mixed, p1)
	c2 := dialMixedTarget(t, mixed, p2)
	c3 := dialMixedTarget(t, mixed, p3)
	direct := dialMixedTarget(t, mixed, pDirect)
	chains := waitConnectionCount(t, ctrl, secret, 4)
	seenGroups := map[string]bool{}
	for _, chain := range chains {
		if len(chain) == 0 || chain[0] != "DIRECT" {
			t.Fatalf("unexpected chain: %v", chain)
		}
		for _, name := range chain {
			if name == "G1" || name == "G2" || name == "G3" {
				seenGroups[name] = true
			}
		}
	}
	if len(seenGroups) != 3 {
		t.Fatalf("expected G1/G2/G3 chains, got %v", chains)
	}

	resp, body := controlRequest(t, http.MethodPut, "http://"+ctrl+"/proxies/G1", secret, []byte(`{"name":"DIRECT"}`))
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("same G1 selection: %s %s", resp.Status, body)
	}
	expectConnectionOpen(t, c1)

	resp, body = controlRequest(t, http.MethodPut, "http://"+ctrl+"/proxies/G1", secret, []byte(`{"name":"REJECT"}`))
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("select G1: %s %s", resp.Status, body)
	}
	waitConnectionCount(t, ctrl, secret, 3)
	expectConnectionClosed(t, c1)
	expectConnectionOpen(t, c2)
	expectConnectionOpen(t, c3)
	expectConnectionOpen(t, direct)
	for _, chain := range connectionChains(t, ctrl, secret) {
		for _, name := range chain {
			if name == "G1" {
				t.Fatalf("G1 connection remained after switch: %v", chain)
			}
		}
	}
}

func TestProfileAndModeChangesCloseAllConnections(t *testing.T) {
	p1, p2 := startTCPEcho(t), startTCPEcho(t)
	config := fmt.Sprintf(`profile: {store-selected: false}
proxy-groups:
  - {name: G1, type: select, proxies: [DIRECT, REJECT]}
  - {name: G2, type: select, proxies: [DIRECT, REJECT]}
rules:
  - DST-PORT,%d,G1
  - DST-PORT,%d,G2
  - MATCH,DIRECT`, p1, p2)
	mixed, ctrl, secret := startTestCore(t, "mode: rule\n"+config)
	c1 := dialMixedTarget(t, mixed, p1)
	c2 := dialMixedTarget(t, mixed, p2)
	waitConnectionCount(t, ctrl, secret, 2)

	resp, body := controlRequest(t, http.MethodPatch, "http://"+ctrl+"/configs", secret, []byte(`{"tun":{"enable":false}}`))
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("patch TUN: %s %s", resp.Status, body)
	}
	expectConnectionOpen(t, c1)
	expectConnectionOpen(t, c2)
	resp, body = controlRequest(t, http.MethodPost, "http://"+ctrl+"/cx/mode", secret, []byte(`{"mode":"rule"}`))
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("same mode post: %s %s", resp.Status, body)
	}
	expectConnectionOpen(t, c1)
	expectConnectionOpen(t, c2)

	payload, err := json.Marshal(map[string]string{
		"payload": fmt.Sprintf("mixed-port: %d\nallow-lan: false\nmode: rule\n%s\n", mixed, config),
	})
	if err != nil {
		t.Fatal(err)
	}
	resp, body = controlRequest(t, http.MethodPut, "http://"+ctrl+"/configs", secret, payload)
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("replace config: %s %s", resp.Status, body)
	}
	waitConnectionCount(t, ctrl, secret, 0)
	expectConnectionClosed(t, c1)
	expectConnectionClosed(t, c2)

	c1 = dialMixedTarget(t, mixed, p1)
	c2 = dialMixedTarget(t, mixed, p2)
	waitConnectionCount(t, ctrl, secret, 2)
	resp, body = controlRequest(t, http.MethodPatch, "http://"+ctrl+"/configs", secret, []byte(`{"mode":"direct"}`))
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("patch mode: %s %s", resp.Status, body)
	}
	waitConnectionCount(t, ctrl, secret, 0)
	expectConnectionClosed(t, c1)
	expectConnectionClosed(t, c2)

	direct := dialMixedTarget(t, mixed, p1)
	waitConnectionCount(t, ctrl, secret, 1)
	resp, body = controlRequest(t, http.MethodPatch, "http://"+ctrl+"/configs", secret, []byte(`{"mode":"direct"}`))
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("same mode patch: %s %s", resp.Status, body)
	}
	expectConnectionOpen(t, direct)

	resp, body = controlRequest(t, http.MethodPost, "http://"+ctrl+"/cx/mode", secret, []byte(`{"mode":"global"}`))
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("post mode: %s %s", resp.Status, body)
	}
	waitConnectionCount(t, ctrl, secret, 0)
	expectConnectionClosed(t, direct)

	global := dialMixedTarget(t, mixed, p1)
	chains := waitConnectionCount(t, ctrl, secret, 1)
	foundGlobal := false
	for _, chain := range chains {
		for _, name := range chain {
			if name == "GLOBAL" {
				foundGlobal = true
			}
		}
	}
	if !foundGlobal {
		t.Fatalf("global connection missing GLOBAL chain: %v", chains)
	}
	resp, body = controlRequest(t, http.MethodPut, "http://"+ctrl+"/proxies/GLOBAL", secret, []byte(`{"name":"REJECT"}`))
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("select GLOBAL: %s %s", resp.Status, body)
	}
	waitConnectionCount(t, ctrl, secret, 0)
	expectConnectionClosed(t, global)
}

func TestFailedPublicationAndRollbackKeepConnections(t *testing.T) {
	p := startTCPEcho(t)
	config := fmt.Sprintf(`profile: {store-selected: false}
proxy-groups:
  - {name: G1, type: select, proxies: [DIRECT, REJECT]}
rules:
  - DST-PORT,%d,G1
  - MATCH,DIRECT`, p)
	mixed, ctrl, secret := startTestCore(t, "mode: rule\n"+config)
	conn := dialMixedTarget(t, mixed, p)
	waitConnectionCount(t, ctrl, secret, 1)

	next, err := parseRuntime([]byte(fmt.Sprintf("mixed-port: %d\nallow-lan: false\nmode: direct\n%s\n", mixed, config)))
	if err != nil {
		t.Fatal(err)
	}
	coreMu.Lock()
	err = currentController.runtime.replace(next, func() error { return errors.New("injected publication failure") })
	coreMu.Unlock()
	if !errors.Is(err, errPublish) {
		t.Fatalf("replace error = %v, want publish failure", err)
	}
	expectConnectionOpen(t, conn)

	direct := tunnel.Direct
	coreMu.Lock()
	err = currentController.runtime.patch(runtimePatch{Mode: &direct}, func() error { return errors.New("injected publication failure") })
	coreMu.Unlock()
	if !errors.Is(err, errPublish) || tunnel.Mode() != tunnel.Rule {
		t.Fatalf("mode patch error = %v, mode = %v", err, tunnel.Mode())
	}
	expectConnectionOpen(t, conn)
}

func TestWebModePatchClosesConnectionsAfterPublish(t *testing.T) {
	p := startTCPEcho(t)
	mixed, ctrl, secret := startTestCore(t, "mode: rule\nrules: [\"MATCH,DIRECT\"]")
	conn := dialMixedTarget(t, mixed, p)
	waitConnectionCount(t, ctrl, secret, 1)

	s := WebProfiles{override: &profiles.State{}}
	s.state.Revision = "r1"
	direct := tunnel.Direct
	if _, err := s.patch(runtimePatch{Mode: &direct}, `"r1"`); err != nil {
		t.Fatal(err)
	}
	waitConnectionCount(t, ctrl, secret, 0)
	expectConnectionClosed(t, conn)
}

func TestWebCommitClosesConnectionsOnlyWhenActiveSourceChanges(t *testing.T) {
	p := startTCPEcho(t)
	mixed, ctrl, secret := startTestCore(t, "mode: rule\nrules: [\"MATCH,DIRECT\"]")
	conn := dialMixedTarget(t, mixed, p)
	waitConnectionCount(t, ctrl, secret, 1)

	urlA, urlB := "https://example.org/a", "https://example.org/b"
	runtime := fmt.Sprintf("mode: rule\nmixed-port: %d\nallow-lan: false\nrules: [\"MATCH,DIRECT\"]\n", mixed)
	s := WebProfiles{home: t.TempDir(), validURL: func(string) bool { return true }}
	s.state = profiles.State{
		Catalog: profiles.Catalog{
			Revision: "r1",
			ActiveID: "a",
			Profiles: []profiles.Profile{
				{ID: "a", Name: "a", URL: &urlA, RawYAML: "rules: [\"MATCH,DIRECT\"]\n", UpdatedAt: time.Now()},
				{ID: "b", Name: "b", URL: &urlB, RawYAML: "rules: [\"MATCH,DIRECT\"]\n", UpdatedAt: time.Now()},
			},
		},
		Runtime: runtime,
	}
	s.liveYAML = runtime

	// Reapplying the current profile does not disconnect it.
	next := s.state
	next.Revision = "r2"
	if err := s.commit(next, true); err != nil {
		t.Fatal(err)
	}
	expectConnectionOpen(t, conn)

	// Updating the active source disconnects.
	next = s.state
	next.Revision = "r3"
	next.Profiles = append([]profiles.Profile(nil), s.state.Profiles...)
	next.Profiles[0].RawYAML = "rules: [\"MATCH,DIRECT\"]\n# updated\n"
	if err := s.commit(next, true); err != nil {
		t.Fatal(err)
	}
	waitConnectionCount(t, ctrl, secret, 0)
	expectConnectionClosed(t, conn)

	// Switching to another profile disconnects.
	conn = dialMixedTarget(t, mixed, p)
	waitConnectionCount(t, ctrl, secret, 1)
	next = s.state
	next.Revision = "r4"
	next.ActiveID = "b"
	if err := s.commit(next, true); err != nil {
		t.Fatal(err)
	}
	waitConnectionCount(t, ctrl, secret, 0)
	expectConnectionClosed(t, conn)
}
