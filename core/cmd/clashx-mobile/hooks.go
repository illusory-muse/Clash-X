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
	"unsafe"

	"github.com/metacubex/mihomo/component/dialer"
	"github.com/metacubex/mihomo/component/process"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/dns"
)

var vpnState vpnCallbacks

// Mihomo's dialer may invoke its global callback after a restart. Keep the
// functions stable and pin the JNI reference only for the duration of each call.
func init() {
	dialer.DefaultSocketHook = vpnState.protectSocket
	process.DefaultPackageNameResolver = resolvePackageName
}

func attachVPN(env, vpn unsafe.Pointer) error {
	vpnState.mu.Lock()
	defer vpnState.mu.Unlock()
	if rc := C.cx_jni_attach(env, vpn); rc != 0 {
		return fmt.Errorf("无法绑定 VpnService.protect (code %d)", int(rc))
	}
	vpnState.protect = func(fd uintptr) bool { return C.cx_call_protect(C.jint(fd)) != 0 }
	updateSystemDNSLocked()
	return nil
}

func detachVPN(env unsafe.Pointer) {
	vpnState.mu.Lock()
	defer vpnState.mu.Unlock()
	vpnState.protect = nil
	C.cx_jni_release(env)
	vpnState.dns.update("", dns.UpdateSystemDNS)
}

// resolvePackageName supplies Android UID/package metadata under the CMFA
// build tag. mihomo's CMFA mode skips the native process lookup and delegates
// to process.DefaultPackageNameResolver; without this hook PROCESS-NAME rules
// and process names in the connections view would stay empty.
func resolvePackageName(metadata *constant.Metadata) (string, error) {
	vpnState.mu.RLock()
	defer vpnState.mu.RUnlock()
	if vpnState.protect == nil {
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
	vpnState.mu.RLock()
	defer vpnState.mu.RUnlock()
	if vpnState.protect != nil {
		updateSystemDNSLocked()
	}
}

func updateSystemDNSLocked() {
	if ptr := C.cx_call_system_dns(); ptr != nil {
		raw := C.GoString(ptr)
		C.cx_free(unsafe.Pointer(ptr))
		vpnState.dns.update(raw, dns.UpdateSystemDNS)
	}
}
