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

	"github.com/metacubex/mihomo/component/dialer"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub"
	"github.com/sirupsen/logrus"
	"go.yaml.in/yaml/v3"
)

var (
	stateMu      sync.Mutex
	coreRunning  bool
	protectHooks = false
	ownedTunFd   = -1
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

func patchTunForFD(raw []byte, fd int) ([]byte, error) {
	var doc yaml.Node
	if err := yaml.Unmarshal(raw, &doc); err != nil {
		return nil, fmt.Errorf("配置 YAML 解析失败: %w", err)
	}
	if len(doc.Content) == 0 || doc.Content[0].Kind != yaml.MappingNode {
		return nil, errors.New("配置文件根节点必须是 YAML 映射")
	}
	root := doc.Content[0]

	tunNode := findMapValue(root, "tun")
	if tunNode == nil {
		tunNode = &yaml.Node{Kind: yaml.MappingNode}
		setMapValue(root, "tun", tunNode)
	}
	if tunNode.Kind != yaml.MappingNode {
		return nil, errors.New("tun 配置必须是映射")
	}
	if fd <= 0 {
		// Local-only daemon mode (VPN master switch off): keep the core alive
		// with local proxy/API listeners but no TUN takeover.
		setMapValue(tunNode, "enable", boolNode(false))
		removeMapValue(tunNode, "file-descriptor")
		return yaml.Marshal(&doc)
	}
	setMapValue(tunNode, "enable", boolNode(true))
	setMapValue(tunNode, "file-descriptor", intNode(fd))
	setMapValue(tunNode, "auto-route", boolNode(false))
	setMapValue(tunNode, "auto-detect-interface", boolNode(false))
	if findMapValue(tunNode, "stack") == nil {
		setMapValue(tunNode, "stack", stringNode("mixed"))
	}
	if findMapValue(tunNode, "dns-hijack") == nil {
		seq := &yaml.Node{Kind: yaml.SequenceNode}
		seq.Content = append(seq.Content, stringNode("any:53"))
		setMapValue(tunNode, "dns-hijack", seq)
	}
	return yaml.Marshal(&doc)
}

func findMapValue(mapping *yaml.Node, key string) *yaml.Node {
	for i := 0; i+1 < len(mapping.Content); i += 2 {
		if mapping.Content[i].Value == key {
			return mapping.Content[i+1]
		}
	}
	return nil
}

func setMapValue(mapping *yaml.Node, key string, value *yaml.Node) {
	for i := 0; i+1 < len(mapping.Content); i += 2 {
		if mapping.Content[i].Value == key {
			mapping.Content[i+1] = value
			return
		}
	}
	mapping.Content = append(mapping.Content, stringNode(key), value)
}

func removeMapValue(mapping *yaml.Node, key string) {
	for i := 0; i+1 < len(mapping.Content); i += 2 {
		if mapping.Content[i].Value == key {
			mapping.Content = append(mapping.Content[:i], mapping.Content[i+2:]...)
			return
		}
	}
}

func stringNode(value string) *yaml.Node {
	return &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!str", Value: value}
}

func intNode(value int) *yaml.Node {
	return &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!int", Value: fmt.Sprintf("%d", value)}
}

func boolNode(value bool) *yaml.Node {
	if value {
		return &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!bool", Value: "true"}
	}
	return &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!bool", Value: "false"}
}

func installProtectHook() error {
	stateMu.Lock()
	defer stateMu.Unlock()
	if protectHooks {
		return nil
	}
	dialer.DefaultSocketHook = func(network, address string, conn syscall.RawConn) error {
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
	protectHooks = true
	return nil
}

func removeProtectHook() {
	stateMu.Lock()
	defer stateMu.Unlock()
	if protectHooks {
		dialer.DefaultSocketHook = nil
		protectHooks = false
	}
}

//export Java_com_clashx_core_NativeCore_start
func Java_com_clashx_core_NativeCore_start(env unsafe.Pointer, thiz unsafe.Pointer, homeDirJ unsafe.Pointer, configPathJ unsafe.Pointer, fd C.jint, vpn unsafe.Pointer, controllerJ unsafe.Pointer, secretJ unsafe.Pointer) unsafe.Pointer {
	homeDir := goString(env, homeDirJ)
	configPath := goString(env, configPathJ)
	controller := goString(env, controllerJ)
	secret := goString(env, secretJ)

	// The fd handed over by Kotlin is always owned by this function until a
	// successful start commits it to ownedTunFd. Any early failure must close
	// it so Android can tear the VPN interface down.
	incomingFd := int(fd)
	pendingFd := incomingFd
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
	if err := os.MkdirAll(homeDir, 0o755); err != nil {
		return fail(fmt.Errorf("无法创建数据目录: %w", err))
	}
	raw, err := os.ReadFile(configPath)
	if err != nil {
		return fail(fmt.Errorf("无法读取运行时配置: %w", err))
	}

	// sing-tun wraps the descriptor in an os.File and closes it on stop. Give
	// it a private dup so pendingFd is closed exactly once here on stop,
	// without double-closing the descriptor sing-tun owns.
	tunFd := 0
	if pendingFd > 0 {
		dup, dupErr := syscall.Dup(pendingFd)
		if dupErr != nil {
			return fail(fmt.Errorf("复制 TUN 文件描述符失败: %w", dupErr))
		}
		tunFd = dup
	}
	patched, err := patchTunForFD(raw, tunFd)
	if err != nil {
		if tunFd > 0 {
			_ = syscall.Close(tunFd)
		}
		return fail(err)
	}

	stateMu.Lock()
	if coreRunning {
		stateMu.Unlock()
		if tunFd > 0 {
			_ = syscall.Close(tunFd)
		}
		return fail(errors.New("内核已在运行"))
	}
	stateMu.Unlock()

	attached := false
	if tunFd > 0 {
		if rc := C.cx_jni_attach(env, vpn); rc != 0 {
			_ = syscall.Close(tunFd)
			return fail(fmt.Errorf("无法绑定 VpnService.protect (code %d)", int(rc)))
		}
		attached = true
		if err := installProtectHook(); err != nil {
			C.cx_jni_release(env)
			_ = syscall.Close(tunFd)
			return fail(err)
		}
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
		removeProtectHook()
		if attached {
			C.cx_jni_release(env)
		}
		if tunFd > 0 {
			_ = syscall.Close(tunFd)
		}
		return fail(fmt.Errorf("Mihomo 内核启动失败: %w", err))
	}

	stateMu.Lock()
	coreRunning = true
	// Never store 0 here: fd 0 is stdin, and treating it as an owned TUN fd
	// makes the next stop close stdin and causes the next establish dup to
	// reuse fd 0 (which would be mistaken for local-only mode).
	if pendingFd > 0 {
		ownedTunFd = pendingFd
	} else {
		ownedTunFd = -1
	}
	pendingFd = 0
	stateMu.Unlock()
	return nil
}

//export Java_com_clashx_core_NativeCore_stop
func Java_com_clashx_core_NativeCore_stop(env unsafe.Pointer, thiz unsafe.Pointer) {
	stateMu.Lock()
	wasRunning := coreRunning
	coreRunning = false
	tunFd := ownedTunFd
	ownedTunFd = -1
	stateMu.Unlock()
	if wasRunning {
		// StopAll closes the private dup owned by sing-tun.
		cxcore.StopAll()
	}
	if tunFd > 0 {
		// Close our own incoming descriptor exactly once; Kotlin keeps and
		// closes the original ParcelFileDescriptor separately. Never close 0.
		_ = syscall.Close(tunFd)
	}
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
