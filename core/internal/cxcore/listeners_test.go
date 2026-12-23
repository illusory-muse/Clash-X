package cxcore

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"path/filepath"
	"strings"
	"testing"

	"github.com/metacubex/mihomo/constant"
	custom "github.com/metacubex/mihomo/listener/inbound"
	"github.com/metacubex/mihomo/tunnel"
)

func TestRepeatedCustomListenerRestoresOnlyCurrentSockets(t *testing.T) {
	a := freePort(t)
	b := freePort(t, a)
	opt := &custom.MixedOption{
		BaseOption: custom.BaseOption{Listen: "127.0.0.1", Port: fmt.Sprintf("%d/%d", a, b)},
		UDP:        true,
	}
	original, err := custom.NewMixed(opt)
	if err != nil {
		t.Fatal(err)
	}
	for range 3 {
		l := &checkedInbound{InboundListener: original}
		if err := l.Listen(tunnel.Tunnel); err != nil {
			t.Fatal(err)
		}
		if got := l.Address(); got != original.RawAddress() || opt.ListenConfigForAPI != nil {
			_ = l.Close()
			t.Fatalf("restored listeners retained previous sockets or reservations: %s", got)
		}
		for _, port := range []int{a, b} {
			assertMixedBound(t, port)
			if probeSockets(fmt.Sprintf("127.0.0.1:%d", port), false, true) == nil {
				_ = l.Close()
				t.Fatalf("claimed UDP socket %d was released", port)
			}
		}
		if err := l.Close(); err != nil {
			t.Fatal(err)
		}
		for _, port := range []int{a, b} {
			if err := probePort(fmt.Sprintf("127.0.0.1:%d", port), true); err != nil {
				t.Fatalf("closed custom listener left a socket bound: %v", err)
			}
		}
	}
}

// Simulate an adapter that accepts just one socket from a multi-port config.
type firstTCPOnly struct {
	*custom.Mixed
	active net.Listener
}

func (l *firstTCPOnly) Listen(constant.Tunnel) error {
	addr, _, _ := strings.Cut(l.RawAddress(), ",")
	var err error
	l.active, err = l.ListenConfig().Listen(context.Background(), "tcp", addr)
	return err
}

func TestCustomListenerReleasesUnclaimedReservations(t *testing.T) {
	a := freePort(t)
	b := freePort(t, a)
	mixed, err := custom.NewMixed(&custom.MixedOption{
		BaseOption: custom.BaseOption{Listen: "127.0.0.1", Port: fmt.Sprintf("%d/%d", a, b)},
		UDP:        true,
	})
	if err != nil {
		t.Fatal(err)
	}
	l := &firstTCPOnly{Mixed: mixed}
	if err := listenInbound(l, tunnel.Tunnel); err != nil {
		t.Fatal(err)
	}
	defer l.active.Close()
	for _, port := range []int{a, b} {
		addr := fmt.Sprintf("127.0.0.1:%d", port)
		if err := probeSockets(addr, addr != l.active.Addr().String(), true); err != nil {
			t.Fatalf("unused reservation leaked: %v", err)
		}
	}
	assertMixedBound(t, listenPort(l.active.Addr().String()))
}

func TestTProxyPreflightRejectsCompetingUDPForward(t *testing.T) {
	port := freePort(t)
	cfg, err := parseRuntime([]byte(fmt.Sprintf("tproxy-port: %d\ntunnels: ['udp,127.0.0.1:%d,127.0.0.1:1,DIRECT']", port, port)))
	if err != nil {
		t.Fatal(err)
	}
	if preflightListeners(nil, cfg) == nil {
		t.Fatal("TProxy and a UDP forward claimed the same address")
	}
}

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
					cfg, err := ParseMobileConfig(append([]byte(subscriptionSnapshot), data...), ctrl, "test", 0)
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
				dialMixed(t, mixedPort)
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
	if err := socksGreeting(addr); err != nil {
		t.Fatal(err)
	}
}
