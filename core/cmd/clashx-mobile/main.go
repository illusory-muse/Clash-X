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
	"unsafe"

	"clashx/core/internal/cxcore"

	"github.com/metacubex/mihomo/constant"
	"github.com/sirupsen/logrus"
	"golang.org/x/sys/unix"
)

var (
	stateMu     sync.Mutex
	coreRunning bool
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
	cs := C.CString(text)
	defer C.cx_free(unsafe.Pointer(cs))
	return C.cx_new_string(env, cs)
}

//export Java_com_clashx_core_NativeCore_start
func Java_com_clashx_core_NativeCore_start(env unsafe.Pointer, thiz unsafe.Pointer, homeDirJ unsafe.Pointer, configPathJ unsafe.Pointer, fd C.jint, vpn unsafe.Pointer, controllerJ unsafe.Pointer, secretJ unsafe.Pointer) unsafe.Pointer {
	stateMu.Lock()
	defer stateMu.Unlock()
	err := startCore(env, vpn, int(fd), goString(env, homeDirJ), goString(env, configPathJ), goString(env, controllerJ), goString(env, secretJ))
	if err != nil {
		return javaString(env, err.Error())
	}
	coreRunning = true
	return nil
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
	if coreRunning {
		return errors.New("内核已在运行")
	}
	if home == "" || path == "" || controller == "" || secret == "" {
		return errors.New("缺少核心启动参数")
	}
	if err := os.MkdirAll(home, 0o755); err != nil {
		return fmt.Errorf("无法创建数据目录: %w", err)
	}
	raw, err := os.ReadFile(path)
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
	applying = true
	return cxcore.ApplyMobileConfig(cfg, updateSystemDNS)
}

//export Java_com_clashx_core_NativeCore_reload
func Java_com_clashx_core_NativeCore_reload(env unsafe.Pointer, thiz unsafe.Pointer, pathJ unsafe.Pointer) unsafe.Pointer {
	stateMu.Lock()
	defer stateMu.Unlock()
	if !coreRunning {
		return javaString(env, "内核服务已停止")
	}
	if err := cxcore.ReloadMobileConfig(goString(env, pathJ)); err != nil {
		return javaString(env, err.Error())
	}
	return nil
}

//export Java_com_clashx_core_NativeCore_onNetworkChanged
func Java_com_clashx_core_NativeCore_onNetworkChanged(env unsafe.Pointer, thiz unsafe.Pointer) {
	cxcore.NotifyNetworkChanged("android")
}

//export Java_com_clashx_core_NativeCore_stop
func Java_com_clashx_core_NativeCore_stop(env unsafe.Pointer, thiz unsafe.Pointer) {
	stateMu.Lock()
	defer stateMu.Unlock()
	if coreRunning {
		cxcore.StopAll()
		detachVPN(env)
		coreRunning = false
	}
}
