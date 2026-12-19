//go:build android && cgo

package main

/*
#include "jni_helpers.h"
*/
import "C"

import (
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"unsafe"

	"clashx/core/internal/cxcore"

	"github.com/metacubex/mihomo/component/dialer"
	"github.com/metacubex/mihomo/component/process"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/dns"
	"github.com/metacubex/mihomo/hub"
	"github.com/sirupsen/logrus"
	"go.yaml.in/yaml/v3"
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

func patchTunForFD(raw []byte, fd int, useVpn bool) ([]byte, error) {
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
	if !useVpn {
		// Local-only daemon mode (VPN master switch off): keep the core alive
		// with local proxy/API listeners but no TUN takeover.
		setMapValue(tunNode, "enable", boolNode(false))
		removeMapValue(tunNode, "file-descriptor")
		return yaml.Marshal(&doc)
	}
	if fd <= 0 {
		return nil, fmt.Errorf("无效的 VPN 文件描述符: %d", fd)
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

// resolvePackageName supplies Android UID/package metadata under the CMFA
// build tag. mihomo's CMFA mode skips the native process lookup and delegates
// to process.DefaultPackageNameResolver; without this hook PROCESS-NAME rules
// and process names in the connections view would stay empty.
func resolvePackageName(metadata *constant.Metadata) (string, error) {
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

func installPackageResolver() {
	process.DefaultPackageNameResolver = resolvePackageName
	if ptr := C.cx_call_system_dns(); ptr != nil {
		raw := C.GoString(ptr)
		C.cx_free(unsafe.Pointer(ptr))
		servers := make([]string, 0, 4)
		for _, part := range strings.Split(raw, ",") {
			if addr := strings.TrimSpace(part); addr != "" {
				servers = append(servers, net.JoinHostPort(addr, "53"))
			}
		}
		if len(servers) > 0 {
			dns.UpdateSystemDNS(servers)
		}
	}
}

func removePackageResolver() {
	process.DefaultPackageNameResolver = nil
	dns.UpdateSystemDNS(nil)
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
