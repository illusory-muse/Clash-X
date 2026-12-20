//go:build cx_android_dialer && linux

package cxcore

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"sync/atomic"
	"syscall"
	"testing"

	"github.com/metacubex/mihomo/component/dialer"
)

func TestSocketPolicyFollowsVPNAttachment(t *testing.T) {
	var calls atomic.Int32
	protected := errors.New("test socket protected")
	previous := dialer.DefaultSocketHook
	dialer.DefaultSocketHook = func(_, _ string, _ syscall.RawConn) error {
		calls.Add(1)
		return protected
	}
	t.Cleanup(func() {
		dialer.SocketHookActive.Store(false)
		dialer.DefaultSocketHook = previous
	})
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	for _, attached := range []bool{false, true, false} {
		dialer.SocketHookActive.Store(attached)
		calls.Store(0)
		conn, err := dialer.DialContext(context.Background(), "tcp4", listener.Addr().String())
		if conn != nil {
			_ = conn.Close()
		}
		if attached && !errors.Is(err, protected) || !attached && err != nil {
			t.Fatalf("TCP: attached=%t err=%v", attached, err)
		}
		packet, err := dialer.ListenPacket(context.Background(), "udp4", "127.0.0.1:0", netip.AddrPort{})
		if packet != nil {
			_ = packet.Close()
		}
		if attached {
			if !errors.Is(err, protected) || calls.Load() != 2 {
				t.Fatalf("VPN callback: calls=%d err=%v", calls.Load(), err)
			}
		} else if err != nil || calls.Load() != 0 {
			t.Fatalf("detached callback: calls=%d err=%v", calls.Load(), err)
		}
	}
}
