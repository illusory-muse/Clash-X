//go:build android && cgo

package main

/*
#include "jni_helpers.h"
#include <stdlib.h>
*/
import "C"

import (
	"fmt"
	"net"
	"strconv"
	"unsafe"

	"clashx/core/internal/cxcore"
)

// attachVPN binds the VpnService callbacks concord calls through its
// platform host: protect(fd) for outbound sockets, UID/package resolution
// for process rules, and the underlying system DNS for network updates.
func attachVPN(env, vpn unsafe.Pointer) error {
	if rc := C.cx_jni_attach(env, vpn); rc != 0 {
		return fmt.Errorf("无法绑定 VpnService.protect (code %d)", int(rc))
	}
	if err := cxcore.SetPlatformHost(&cxcore.PlatformHost{
		Protect: func(fd int) bool {
			return C.cx_call_protect(C.jint(fd)) != 0
		},
		ResolveUID: func(protocol int, source, target string) int {
			srcIP, srcPort := splitHostPort(source)
			dstIP, dstPort := splitHostPort(target)
			if srcIP == "" || dstIP == "" {
				return -1
			}
			csrc := C.CString(srcIP)
			cdst := C.CString(dstIP)
			defer C.free(unsafe.Pointer(csrc))
			defer C.free(unsafe.Pointer(cdst))
			return int(C.cx_call_resolve_uid(C.jint(protocol), csrc, C.jint(srcPort), cdst, C.jint(dstPort)))
		},
		ResolvePackage: func(uid int) string {
			if uid <= 0 {
				return ""
			}
			ptr := C.cx_call_resolve_package(C.jint(uid))
			if ptr == nil {
				return ""
			}
			defer C.cx_free(unsafe.Pointer(ptr))
			return C.GoString(ptr)
		},
		SystemDNS: func() string {
			ptr := C.cx_call_system_dns()
			if ptr == nil {
				return ""
			}
			defer C.cx_free(unsafe.Pointer(ptr))
			return C.GoString(ptr)
		},
		NetworkInfo: func() string {
			ptr := C.cx_call_network_info()
			if ptr == nil {
				return ""
			}
			defer C.cx_free(unsafe.Pointer(ptr))
			return C.GoString(ptr)
		},
	}); err != nil {
		// Without the platform host every socket stays unprotected;
		// fail the start instead of timing out every node.
		C.cx_jni_release(env)
		return err
	}
	return nil
}

func detachVPN(env unsafe.Pointer) {
	_ = cxcore.SetPlatformHost(nil)
	C.cx_jni_release(env)
}

func splitHostPort(address string) (string, int) {
	host, port, err := net.SplitHostPort(address)
	if err != nil {
		return "", 0
	}
	value, err := strconv.Atoi(port)
	if err != nil {
		return "", 0
	}
	return host, value
}

// updateSystemDNS is the network-refresh hook. Concord reads the current
// system DNS through the platform host when the host forwards
// network.update, so there is nothing to push here.
func updateSystemDNS() {}
