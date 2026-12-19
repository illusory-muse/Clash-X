//go:build android && cgo

package main

/*
#include "jni_helpers.h"
*/
import "C"

import (
	"errors"
	"fmt"
	"os"
	"sync"
	"syscall"
	"unsafe"

	"clashx/core/internal/cxcore"

	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub"
	"github.com/sirupsen/logrus"
)

var (
	stateMu      sync.Mutex
	coreRunning  bool
	protectHooks = false
)

func main() {}

func goString(env unsafe.Pointer, jstr unsafe.Pointer) string {
	if jstr == nil {
		return ""
	}
	ptr := C.cx_get_string(env, jstr)
	if ptr == nil {
		return ""
	}
	defer C.cx_free(unsafe.Pointer(ptr))
	return C.GoString(ptr)
}

func javaString(env unsafe.Pointer, text string) unsafe.Pointer {
	if text == "" {
		return nil
	}
	cs := C.CString(text)
	defer C.cx_free(unsafe.Pointer(cs))
	return C.cx_new_string(env, cs)
}

//export Java_com_clashx_core_NativeCore_start
func Java_com_clashx_core_NativeCore_start(env unsafe.Pointer, thiz unsafe.Pointer, homeDirJ unsafe.Pointer, configPathJ unsafe.Pointer, fd C.jint, vpn unsafe.Pointer, controllerJ unsafe.Pointer, secretJ unsafe.Pointer) unsafe.Pointer {
	homeDir := goString(env, homeDirJ)
	configPath := goString(env, configPathJ)
	controller := goString(env, controllerJ)
	secret := goString(env, secretJ)

	// The fd handed over by Kotlin belongs to the native core once parsing
	// succeeds (sing-tun closes it on StopAll). Any early failure must close it
	// here so Android can tear the VPN interface down.
	useVpn := vpn != nil
	pendingFd := int(fd)
	if !useVpn {
		pendingFd = 0
	}
	closePending := func() {
		if pendingFd > 0 {
			_ = syscall.Close(pendingFd)
			pendingFd = 0
		}
	}
	fail := func(err error) unsafe.Pointer {
		closePending()
		return javaString(env, err.Error())
	}

	if homeDir == "" || configPath == "" || controller == "" {
		return fail(errors.New("缺少核心启动参数"))
	}
	if useVpn && pendingFd <= 2 {
		return fail(fmt.Errorf("无效的 VPN 文件描述符: %d", pendingFd))
	}
	if err := os.MkdirAll(homeDir, 0o755); err != nil {
		return fail(fmt.Errorf("无法创建数据目录: %w", err))
	}
	raw, err := os.ReadFile(configPath)
	if err != nil {
		return fail(fmt.Errorf("无法读取运行时配置: %w", err))
	}
	patched, err := patchTunForFD(raw, pendingFd, useVpn)
	if err != nil {
		return fail(err)
	}

	stateMu.Lock()
	if coreRunning {
		stateMu.Unlock()
		return fail(errors.New("内核已在运行"))
	}
	stateMu.Unlock()

	attached := false
	if useVpn {
		if rc := C.cx_jni_attach(env, vpn); rc != 0 {
			return fail(fmt.Errorf("无法绑定 VpnService.protect (code %d)", int(rc)))
		}
		attached = true
		if err := installProtectHook(); err != nil {
			C.cx_jni_release(env)
			return fail(err)
		}
		installPackageResolver()
	}

	if err := cxcore.EnsureGeodata(homeDir); err != nil {
		logrus.Warnf("[ClashX] seed geodata failed: %v", err)
	}
	constant.SetHomeDir(homeDir)
	constant.SetConfig(configPath)
	cxcore.RegisterRoutes()

	if err := hub.Parse(
		patched,
		hub.WithExternalController(controller),
		hub.WithSecret(secret),
	); err != nil {
		removePackageResolver()
		removeProtectHook()
		if attached {
			C.cx_jni_release(env)
		}
		if pendingFd > 0 {
			_ = syscall.Close(pendingFd)
			pendingFd = 0
		}
		return fail(fmt.Errorf("Mihomo 内核启动失败: %w", err))
	}

	stateMu.Lock()
	coreRunning = true
	pendingFd = 0
	stateMu.Unlock()
	return nil
}

//export Java_com_clashx_core_NativeCore_stop
func Java_com_clashx_core_NativeCore_stop(env unsafe.Pointer, thiz unsafe.Pointer) {
	stateMu.Lock()
	wasRunning := coreRunning
	coreRunning = false
	stateMu.Unlock()
	if wasRunning {
		// StopAll -> listener.Cleanup -> sing-tun Close closes the TUN fd.
		cxcore.StopAll()
	}
	removePackageResolver()
	removeProtectHook()
	C.cx_jni_release(env)
}

//export Java_com_clashx_core_NativeCore_isRunning
func Java_com_clashx_core_NativeCore_isRunning(env unsafe.Pointer, thiz unsafe.Pointer) C.jint {
	stateMu.Lock()
	defer stateMu.Unlock()
	if coreRunning {
		return 1
	}
	return 0
}
