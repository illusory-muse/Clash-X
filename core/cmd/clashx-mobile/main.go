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
	"unicode/utf16"
	"unsafe"

	"clashx/core/internal/cxcore"

	"github.com/metacubex/mihomo/constant"
	"github.com/sirupsen/logrus"
	"golang.org/x/sys/unix"
)

var (
	stateMu          sync.Mutex
	runningMixedPort int // zero until a new engine has passed all listener checks
)

func main() {}

func goString(env unsafe.Pointer, jstr unsafe.Pointer) string {
	if jstr == nil {
		return ""
	}
	var length C.jsize
	ptr := C.cx_get_string(env, jstr, &length)
	if ptr == nil {
		return ""
	}
	defer C.cx_release_string(env, jstr, ptr)
	return string(utf16.Decode(unsafe.Slice((*uint16)(unsafe.Pointer(ptr)), int(length))))
}

func javaString(env unsafe.Pointer, text string) unsafe.Pointer {
	// JNI's NewStringUTF takes modified UTF-8, not Go's UTF-8. Diagnostic
	// text may contain supplementary characters from profile names.
	units := utf16.Encode([]rune(text))
	return C.cx_new_string(env, (*C.jchar)(unsafe.Pointer(unsafe.SliceData(units))), C.jsize(len(units)))
}

//export Java_com_clashx_core_NativeCore_startAndGetPort
func Java_com_clashx_core_NativeCore_startAndGetPort(env unsafe.Pointer, thiz unsafe.Pointer, homeDirJ unsafe.Pointer, configPathJ unsafe.Pointer, fd C.jint, vpn unsafe.Pointer, controllerJ unsafe.Pointer, secretJ unsafe.Pointer) C.jint {
	stateMu.Lock()
	defer stateMu.Unlock()
	err := startCore(env, vpn, int(fd), goString(env, homeDirJ), goString(env, configPathJ), goString(env, controllerJ), goString(env, secretJ))
	if err != nil {
		if cxcore.StartupFailureKind(err) == cxcore.StartupFailureConfig {
			return -1
		}
		return 0
	}
	return C.jint(runningMixedPort)
}

func startCore(env, vpn unsafe.Pointer, fd int, home, path, controller, secret string) (err error) {
	if (vpn == nil && fd != 0) || (vpn != nil && fd <= 2) {
		return fmt.Errorf("无效的 VPN 文件描述符: %d", fd)
	}
	applying := false
	if vpn != nil {
		// Before apply we own the detached descriptor. During apply sing-tun
		// may consume and close it even on error. Never close a reused socket.
		defer func() {
			if err != nil && (!applying || unix.IoctlIfreq(fd, unix.TUNGETIFF, &unix.Ifreq{}) == nil) {
				_ = unix.Close(fd)
			}
		}()
	}
	if runningMixedPort != 0 {
		return errors.New("内核已在运行")
	}
	if home == "" || path == "" || controller == "" || secret == "" {
		return errors.New("缺少核心启动参数")
	}
	if err := os.MkdirAll(home, 0o755); err != nil {
		return fmt.Errorf("无法创建数据目录: %w", err)
	}
	raw, err := cxcore.ReadMobileRuntimeFile(path)
	if err != nil {
		return fmt.Errorf("无法读取运行时配置: %w", err)
	}
	if vpn != nil {
		if err := attachVPN(env, vpn); err != nil {
			return err
		}
		defer func() {
			if err != nil {
				detachVPN(env)
			}
		}()
	}
	if err := cxcore.EnsureGeodata(home); err != nil {
		logrus.Warnf("[ClashX] seed geodata failed: %v", err)
	}
	constant.SetHomeDir(home)
	constant.SetConfig(path)
	cfg, err := cxcore.ParseMobileConfig(raw, controller, secret, fd)
	if err != nil {
		return fmt.Errorf("Mihomo 内核启动失败: %w", err)
	}
	if err := cxcore.SelectMobileMixedPort(cfg); err != nil {
		return err
	}
	applying = true
	if err := cxcore.ApplyMobileConfig(cfg, updateSystemDNS); err != nil {
		return err
	}
	runningMixedPort = cfg.General.MixedPort
	return nil
}

// JNI and Binder share the same nullable String contract. Only a confirmed
// rejection allows the service to keep advertising the old endpoint.
const (
	reloadRejected    = "rejected"
	reloadUnconfirmed = "unconfirmed"
)

//export Java_com_clashx_core_NativeCore_reload
func Java_com_clashx_core_NativeCore_reload(env unsafe.Pointer, thiz unsafe.Pointer, pathJ unsafe.Pointer) unsafe.Pointer {
	stateMu.Lock()
	defer stateMu.Unlock()
	if runningMixedPort == 0 {
		return javaString(env, reloadUnconfirmed)
	}
	err := cxcore.ReloadMobileConfig(goString(env, pathJ))
	switch {
	case err == nil:
		return nil
	case errors.Is(err, cxcore.ErrMobileReloadRejected):
		return javaString(env, reloadRejected)
	default:
		return javaString(env, reloadUnconfirmed)
	}
}

//export Java_com_clashx_core_NativeCore_onNetworkChanged
func Java_com_clashx_core_NativeCore_onNetworkChanged(env unsafe.Pointer, thiz unsafe.Pointer) {
	cxcore.NotifyNetworkChanged("android")
}

//export Java_com_clashx_core_NativeCore_stop
func Java_com_clashx_core_NativeCore_stop(env unsafe.Pointer, thiz unsafe.Pointer) C.jboolean {
	stateMu.Lock()
	defer stateMu.Unlock()
	if runningMixedPort != 0 {
		reusable := cxcore.StopForRestart()
		detachVPN(env)
		runningMixedPort = 0
		if !reusable {
			return 0
		}
	}
	return 1
}
