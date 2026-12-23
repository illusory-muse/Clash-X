//go:build (android && cgo) || cx_android_dialer

package main

import (
	"fmt"
	"net"
	"slices"
	"strings"
	"sync"
	"syscall"
)

// Mihomo reads DefaultSocketHook from live dialers without synchronization.
// Install it once, as CMFA does. Only our JNI target changes. Even in local
// mode Mihomo takes its hook branch and skips interface, mark and TCP Fast Open.
type vpnCallbacks struct {
	mu      sync.RWMutex // pins the VPN service and JNI method IDs across calls
	protect func(uintptr) bool
	dns     dnsSnapshot
}

func (v *vpnCallbacks) protectSocket(_, _ string, conn syscall.RawConn) error {
	v.mu.RLock()
	defer v.mu.RUnlock()
	if v.protect == nil {
		return nil
	}
	var sockErr error
	if err := conn.Control(func(fd uintptr) {
		if !v.protect(fd) {
			sockErr = fmt.Errorf("VpnService.protect failed for fd %d", fd)
		}
	}); err != nil {
		return err
	}
	return sockErr
}

type dnsSnapshot struct {
	mu      sync.Mutex
	servers []string
}

// Android reports many network changes with the same set of DNS servers.
// Serialize our own writes and avoid replacing an unchanged set. Mihomo's
// internal system resolver readers do not participate in this lock.
func (s *dnsSnapshot) update(raw string, publish func([]string)) {
	var servers []string
	for part := range strings.SplitSeq(raw, ",") {
		if addr := strings.TrimSpace(part); addr != "" {
			servers = append(servers, net.JoinHostPort(addr, "53"))
		}
	}
	slices.Sort(servers)
	servers = slices.Compact(servers)
	s.mu.Lock()
	defer s.mu.Unlock()
	if slices.Equal(s.servers, servers) {
		return
	}
	publish(servers)
	s.servers = servers
}
