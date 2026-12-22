//go:build android && cgo

package main

/*
#include "jni_helpers.h"
*/
import "C"

import (
	"fmt"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"unsafe"

	"github.com/metacubex/mihomo/component/dialer"
	"github.com/metacubex/mihomo/component/process"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/dns"
)

var vpnMu sync.RWMutex

// Mihomo's dialer may invoke its global callback after a restart. Keep the
// functions stable and pin the JNI reference only for the duration of each call.
func init() {
	dialer.DefaultSocketHook = protectSocket
	process.DefaultPackageNameResolver = resolvePackageName
}

func attachVPN(env, vpn unsafe.Pointer) error {
	vpnMu.Lock()
	defer vpnMu.Unlock()
	if rc := C.cx_jni_attach(env, vpn); rc != 0 {
		return fmt.Errorf("无法绑定 VpnService.protect (code %d)", int(rc))
	}
	dialer.SocketHookActive.Store(true)
	updateSystemDNSLocked()
	return nil
}

func detachVPN(env unsafe.Pointer) {
	vpnMu.Lock()
	defer vpnMu.Unlock()
	dialer.SocketHookActive.Store(false)
	C.cx_jni_release(env)
	dns.UpdateSystemDNS(nil)
}

func protectSocket(_, _ string, conn syscall.RawConn) error {
	vpnMu.RLock()
	defer vpnMu.RUnlock()
	if !dialer.SocketHookActive.Load() {
		return nil
	}
	var sockErr error
	if err := conn.Control(func(fd uintptr) {
		if C.cx_call_protect(C.jint(fd)) == 0 {
			sockErr = fmt.Errorf("VpnService.protect failed for fd %d", fd)
		}
	}); err != nil {
		return err
	}
	return sockErr
}

// resolvePackageName supplies Android UID/package metadata under the CMFA
// build tag. mihomo's CMFA mode skips the native process lookup and delegates
// to process.DefaultPackageNameResolver; without this hook PROCESS-NAME rules
// and process names in the connections view would stay empty.
func resolvePackageName(metadata *constant.Metadata) (string, error) {
	vpnMu.RLock()
	defer vpnMu.RUnlock()
	if !dialer.SocketHookActive.Load() {
		return "", process.ErrPlatformNotSupport
	}
	if metadata == nil {
		return "", process.ErrNotFound
	}
	if metadata.Uid != 0 {
		if pkg := callResolvePackage(int(metadata.Uid)); pkg != "" {
			return pkg, nil
		}
	}
	if !metadata.SrcIP.IsValid() {
		return "", process.ErrNotFound
	}
	protocol := 17
	switch metadata.NetWork {
	case constant.TCP:
		protocol = 6
	case constant.UDP:
		protocol = 17
	default:
		return "", process.ErrNotFound
	}
	srcIP := metadata.SrcIP.Unmap().String()
	dstIP := ""
	dstPort := int(metadata.DstPort)
	if metadata.DstIP.IsValid() {
		dstIP = metadata.DstIP.Unmap().String()
	} else if rawDst := rawDstAddrPort(metadata.RawDstAddr); rawDst.IsValid() {
		// For fake-IP connections preHandleMetadata clears DstIP and keeps
		// only Host; Android conntrack still knows the original fake-IP tuple.
		dstIP = rawDst.Addr().Unmap().String()
		dstPort = int(rawDst.Port())
	}
	if dstIP == "" {
		return "", process.ErrNotFound
	}
	csrc := C.CString(srcIP)
	cdst := C.CString(dstIP)
	defer C.cx_free(unsafe.Pointer(csrc))
	defer C.cx_free(unsafe.Pointer(cdst))
	uid := int(C.cx_call_resolve_uid(C.jint(protocol), csrc, C.jint(metadata.SrcPort), cdst, C.jint(dstPort)))
	if uid <= 0 {
		return "", process.ErrNotFound
	}
	metadata.Uid = uint32(uid)
	pkg := callResolvePackage(uid)
	if pkg == "" {
		return "", process.ErrNotFound
	}
	return pkg, nil
}

func rawDstAddrPort(addr net.Addr) netip.AddrPort {
	if addr == nil {
		return netip.AddrPort{}
	}
	if ap, ok := addr.(interface{ AddrPort() netip.AddrPort }); ok {
		if p := ap.AddrPort(); p.IsValid() && p.Port() != 0 {
			return p
		}
	}
	host, port, err := net.SplitHostPort(addr.String())
	if err != nil {
		return netip.AddrPort{}
	}
	ip, err := netip.ParseAddr(host)
	if err != nil {
		return netip.AddrPort{}
	}
	n, err := strconv.Atoi(port)
	if err != nil || n <= 0 || n > 65535 {
		return netip.AddrPort{}
	}
	return netip.AddrPortFrom(ip.Unmap(), uint16(n))
}

func callResolvePackage(uid int) string {
	if uid <= 0 {
		return ""
	}
	ptr := C.cx_call_resolve_package(C.jint(uid))
	if ptr == nil {
		return ""
	}
	defer C.cx_free(unsafe.Pointer(ptr))
	return C.GoString(ptr)
}

func updateSystemDNS() {
	vpnMu.RLock()
	defer vpnMu.RUnlock()
	updateSystemDNSLocked()
}

func updateSystemDNSLocked() {
	if ptr := C.cx_call_system_dns(); ptr != nil {
		raw := C.GoString(ptr)
		C.cx_free(unsafe.Pointer(ptr))
		servers := make([]string, 0, 4)
		for _, part := range strings.Split(raw, ",") {
			if addr := strings.TrimSpace(part); addr != "" {
				servers = append(servers, net.JoinHostPort(addr, "53"))
			}
		}
		dns.UpdateSystemDNS(servers)
	}
}
