//go:build cx_android_dialer && linux && !android

package main

import (
	"context"
	"net"
	"net/netip"
	"reflect"
	"strings"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/metacubex/mihomo/component/dialer"
)

func TestSocketPolicyFollowsVPNAttachment(t *testing.T) {
	var calls atomic.Int32
	var vpn vpnCallbacks
	previous := dialer.DefaultSocketHook
	dialer.DefaultSocketHook = vpn.protectSocket
	t.Cleanup(func() { dialer.DefaultSocketHook = previous })
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	raw, err := listener.(*net.TCPListener).SyscallConn()
	if err != nil {
		t.Fatal(err)
	}
	icmp := dialer.ICMPControl(netip.MustParseAddr("127.0.0.1"))
	for _, phase := range []string{"local", "denied", "enabled", "local"} {
		vpn.mu.Lock()
		vpn.protect = nil
		if phase != "local" {
			vpn.protect = func(fd uintptr) bool {
				calls.Add(1)
				if vpn.mu.TryLock() {
					vpn.mu.Unlock()
					t.Error("the JNI reference can be released during protect")
				}
				return phase == "enabled"
			}
		}
		vpn.mu.Unlock()
		calls.Store(0)
		check := func(kind string, err error) {
			if phase == "denied" {
				if err == nil || !strings.Contains(err.Error(), "VpnService.protect failed") {
					t.Fatalf("%s: protect rejection lost: %v", kind, err)
				}
			} else if err != nil {
				t.Fatalf("%s: phase=%s err=%v", kind, phase, err)
			}
		}
		conn, err := dialer.DialContext(context.Background(), "tcp4", listener.Addr().String())
		if conn != nil {
			_ = conn.Close()
		}
		check("TCP", err)
		packet, err := dialer.ListenPacket(context.Background(), "udp4", "127.0.0.1:0", netip.AddrPort{})
		if packet != nil {
			_ = packet.Close()
		}
		check("UDP", err)
		check("ICMP control", icmp("ip4:icmp", "127.0.0.1", raw))
		want := int32(3)
		if phase == "local" {
			want = 0
		}
		if got := calls.Load(); got != want {
			t.Fatalf("phase=%s protect calls=%d, want %d", phase, got, want)
		}
	}
}

func TestAndroidDNSChanges(t *testing.T) {
	var state dnsSnapshot
	var writes [][]string
	publish := func(servers []string) { writes = append(writes, servers) }
	state.update("", publish)
	// Network validation, link properties and DNS enumeration order can
	// change without introducing any new resolvers.
	var workers sync.WaitGroup
	for range 20 {
		workers.Go(func() { state.update(" 192.0.2.1,fe80::1%wlan0,", publish) })
		workers.Go(func() { state.update("fe80::1%wlan0,192.0.2.1,192.0.2.1", publish) })
	}
	workers.Wait()
	state.update("2001:db8::1", publish)
	state.update("", publish) // detach
	state.update("", publish)
	state.update("2001:db8::1", publish) // reattach to the same network
	want := [][]string{
		{"192.0.2.1:53", "[fe80::1%wlan0]:53"},
		{"[2001:db8::1]:53"},
		nil,
		{"[2001:db8::1]:53"},
	}
	if !reflect.DeepEqual(writes, want) {
		t.Fatalf("DNS writes=%v, want %v", writes, want)
	}
}
