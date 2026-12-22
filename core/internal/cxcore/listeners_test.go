package cxcore

import (
	"encoding/json"
	"fmt"
	"net"
	"path/filepath"
	"testing"
	"time"

	"github.com/metacubex/mihomo/constant"
)

func TestMixedListenerConflictAndRecovery(t *testing.T) {
	for _, mobile := range []bool{false, true} {
		for _, proto := range []string{"tcp", "udp"} {
			t.Run(fmt.Sprintf("mobile=%v/%s", mobile, proto), func(t *testing.T) {
				home := t.TempDir()
				constant.SetHomeDir(home)
				constant.SetConfig(filepath.Join(home, "runtime.yaml"))
				t.Cleanup(StopAll)
				tcp, err := net.Listen("tcp4", "127.0.0.1:0")
				if err != nil {
					t.Fatal(err)
				}
				defer tcp.Close()
				address := tcp.Addr().String()
				mixedPort := tcp.Addr().(*net.TCPAddr).Port
				ctrlPort := freePort(t)
				ctrl := fmt.Sprintf("127.0.0.1:%d", ctrlPort)
				release := tcp.Close
				if proto == "udp" {
					udp, err := net.ListenPacket("udp4", address)
					if err != nil {
						t.Fatal(err)
					}
					defer udp.Close()
					release = udp.Close
					_ = tcp.Close()
				}
				data := []byte(fmt.Sprintf("mixed-port: %d\nallow-lan: false\nrules: [\"MATCH,DIRECT\"]\n", mixedPort))
				start := func() error {
					if !mobile {
						return Start(data, ctrl, "test")
					}
					cfg, err := ParseMobileConfig(data, ctrl, "test", 0)
					if err != nil {
						t.Fatal(err)
					}
					return ApplyMobileConfig(cfg, nil)
				}
				if err := start(); err == nil {
					t.Fatalf("reported success while %s port was occupied", proto)
				}
				if currentController != nil {
					t.Fatal("failed startup retained a controller")
				}
				if err := release(); err != nil {
					t.Fatal(err)
				}
				if err := start(); err != nil {
					t.Fatalf("retry with the same ports: %v", err)
				}
				waitVersion(t, ctrlPort, "test")
				conn, err := net.DialTimeout("tcp4", address, time.Second)
				if err != nil {
					t.Fatal(err)
				}
				_ = conn.Close()
			})
		}
	}
}

func TestRequiredAuxiliaryListeners(t *testing.T) {
	port, ctrl, secret := startControlTestCore(t, "mode: rule")
	occupied, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer occupied.Close()
	busy := occupied.Addr().(*net.TCPAddr).Port
	for _, field := range []string{"port", "socks-port", "redir-port", "tproxy-port"} {
		raw := fmt.Sprintf("mixed-port: %d\n%s: %d\nmode: direct\n", port, field, busy)
		data, _ := json.Marshal(map[string]string{"payload": raw})
		if resp, _ := controlRequest(t, "PUT", "http://"+ctrl+"/configs", secret, data); resp.StatusCode != 409 {
			t.Fatalf("%s status: %d", field, resp.StatusCode)
		}
	}
	assertMixedBound(t, port)
	_, raw := controlRequest(t, "GET", "http://"+ctrl+"/configs", secret, nil)
	var cfg map[string]any
	if json.Unmarshal(raw, &cfg) != nil || cfg["mode"] != "rule" {
		t.Fatal("preflight failure changed mode")
	}
}

func TestIPv6LoopbackBindAndSnapshot(t *testing.T) {
	ln, err := net.Listen("tcp6", "[::1]:0")
	if err != nil {
		t.Skip("no IPv6 loopback")
	}
	port := ln.Addr().(*net.TCPAddr).Port
	_ = ln.Close()
	_, ctrl, secret := startControlTestCore(t, "")
	data, _ := json.Marshal(map[string]any{"allow-lan": true, "bind-address": "::1", "mixed-port": port})
	if resp, body := controlRequest(t, "PATCH", "http://"+ctrl+"/configs", secret, data); resp.StatusCode != 204 {
		t.Fatalf("bind: %d %s", resp.StatusCode, body)
	}
	_, addr, _, _, err := exitProxyDialAddress(exitProxy.Load())
	if err != nil || addr != fmt.Sprintf("[::1]:%d", port) {
		t.Fatal("bad IPv6 listener snapshot")
	}
	conn, err := net.DialTimeout("tcp6", addr, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	_ = conn.Close()
}
