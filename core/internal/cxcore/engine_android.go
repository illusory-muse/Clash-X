//go:build android && cgo

package cxcore

/*
#cgo LDFLAGS: -lconcord -llog

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  void *context;
  bool (*protect)(void *context, int32_t fd);
  int32_t (*resolve_uid)(void *context, int32_t protocol,
                         const char *source, const char *target);
  size_t (*resolve_package)(void *context, int32_t uid, uint8_t *buffer,
                            size_t capacity);
  void (*release)(void *context);
} ConcordPlatformHost;

extern int32_t concord_start(void (*on_thread_start)(void *), void *context);
extern int32_t concord_set_platform_host(const ConcordPlatformHost *host);
extern uint64_t concord_open_callback(bool (*deliver)(void *, const uint8_t *, size_t),
                                      void *context, void (*release)(void *));
extern int32_t concord_send(uint64_t session, const uint8_t *data, size_t len);
extern void concord_close(uint64_t session);
extern uint64_t concord_adopt_fd(int32_t fd);

// Provided by cmd/clashx-mobile's JNI helpers; weak so this package also
// links in tests that do not include the mobile command.
__attribute__((weak)) extern void cx_attach_current_thread(void);

static void cx_thread_start(void *context) {
  (void)context;
  if (cx_attach_current_thread) cx_attach_current_thread();
}

// cgo exports cannot declare const parameters, so the Go callbacks are
// declared without const and cast to concord's const signatures below.
extern bool cxGoDeliver(void *context, uint8_t *data, size_t len);
extern bool cxGoProtect(void *context, int32_t fd);
extern int32_t cxGoResolveUID(void *context, int32_t protocol, char *source, char *target);
extern size_t cxGoResolvePackage(void *context, int32_t uid, uint8_t *buffer, size_t capacity);

static int32_t cx_start(void) { return concord_start(cx_thread_start, NULL); }

static int32_t cx_set_host(int enabled) {
  if (!enabled) return concord_set_platform_host(NULL);
  ConcordPlatformHost host = {
    .context = NULL,
    .protect = cxGoProtect,
    .resolve_uid = (int32_t (*)(void *, int32_t, const char *, const char *))cxGoResolveUID,
    .resolve_package = cxGoResolvePackage,
    .release = NULL,
  };
  return concord_set_platform_host(&host);
}

static uint64_t cx_open(void) {
  return concord_open_callback(
      (bool (*)(void *, const uint8_t *, size_t))cxGoDeliver, NULL, NULL);
}
*/
import "C"

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"path/filepath"
	"strings"
	"sync"
	"time"
	"unsafe"

	"clashx/core/internal/storage"
)

// PlatformHost is the VpnService surface concord calls back into. The
// mobile command registers it while the VPN is up.
type PlatformHost struct {
	Protect        func(fd int) bool
	ResolveUID     func(protocol int, source, target string) int
	ResolvePackage func(uid int) string
	SystemDNS      func() string
	// NetworkInfo returns "interface|gateway" for the default underlying
	// network (either side may be empty), for network.update.
	NetworkInfo func() string
}

var (
	platformMu   sync.RWMutex
	platformHost *PlatformHost
)

// SetPlatformHost registers (or clears, with nil) the VpnService callbacks.
// A rejected registration is an error, not a warning: without the host every
// outbound socket stays unprotected and all nodes time out, which must fail
// the start visibly instead of masquerading as a network problem.
func SetPlatformHost(host *PlatformHost) error {
	platformMu.Lock()
	platformHost = host
	platformMu.Unlock()
	enabled := 0
	if host != nil {
		enabled = 1
	}
	return registerPlatformHost(host != nil, startConcord, func() int32 {
		return int32(C.cx_set_host(C.int(enabled)))
	})
}

func currentPlatformHost() *PlatformHost {
	platformMu.RLock()
	defer platformMu.RUnlock()
	return platformHost
}

//export cxGoProtect
func cxGoProtect(_ unsafe.Pointer, fd C.int32_t) C.bool {
	host := currentPlatformHost()
	return C.bool(host != nil && host.Protect != nil && host.Protect(int(fd)))
}

//export cxGoResolveUID
func cxGoResolveUID(_ unsafe.Pointer, protocol C.int32_t, source, target *C.char) C.int32_t {
	host := currentPlatformHost()
	if host == nil || host.ResolveUID == nil {
		return -1
	}
	return C.int32_t(host.ResolveUID(int(protocol), C.GoString(source), C.GoString(target)))
}

//export cxGoResolvePackage
func cxGoResolvePackage(_ unsafe.Pointer, uid C.int32_t, buffer *C.uint8_t, capacity C.size_t) C.size_t {
	host := currentPlatformHost()
	if host == nil || host.ResolvePackage == nil {
		return 0
	}
	name := host.ResolvePackage(int(uid))
	if len(name) <= int(capacity) && len(name) > 0 {
		dst := unsafe.Slice((*byte)(unsafe.Pointer(buffer)), len(name))
		copy(dst, name)
	}
	return C.size_t(len(name))
}

type rpcFrame struct {
	ID     *int64          `json:"id"`
	Result json.RawMessage `json:"result"`
	Error  *struct {
		Message string `json:"message"`
	} `json:"error"`
}

var (
	rpcMu      sync.Mutex
	rpcSession C.uint64_t
	rpcNextID  int64 = 1
	rpcWaiters       = map[int64]chan rpcFrame{}
)

//export cxGoDeliver
func cxGoDeliver(_ unsafe.Pointer, data *C.uint8_t, length C.size_t) C.bool {
	frame := C.GoBytes(unsafe.Pointer(data), C.int(length))
	var parsed rpcFrame
	if json.Unmarshal(frame, &parsed) != nil || parsed.ID == nil {
		return true // notification
	}
	rpcMu.Lock()
	waiter := rpcWaiters[*parsed.ID]
	delete(rpcWaiters, *parsed.ID)
	rpcMu.Unlock()
	if waiter != nil {
		waiter <- parsed
	}
	return true
}

func rpcCall(method string, params any) error {
	rpcMu.Lock()
	if rpcSession == 0 {
		rpcMu.Unlock()
		return errors.New("concord 会话未打开")
	}
	id := rpcNextID
	rpcNextID++
	waiter := make(chan rpcFrame, 1)
	rpcWaiters[id] = waiter
	session := rpcSession
	rpcMu.Unlock()

	request, err := json.Marshal(map[string]any{
		"jsonrpc": "2.0", "id": id, "method": method, "params": params,
	})
	if err != nil {
		return err
	}
	if C.concord_send(session, (*C.uint8_t)(unsafe.Pointer(&request[0])), C.size_t(len(request))) == 0 {
		rpcMu.Lock()
		delete(rpcWaiters, id)
		rpcMu.Unlock()
		return fmt.Errorf("concord %s 发送失败", method)
	}
	select {
	case frame := <-waiter:
		if frame.Error != nil {
			return fmt.Errorf("concord %s 失败: %s", method, frame.Error.Message)
		}
		return nil
	case <-time.After(30 * time.Second):
		rpcMu.Lock()
		delete(rpcWaiters, id)
		rpcMu.Unlock()
		return fmt.Errorf("concord %s 无响应", method)
	}
}

var concordStarted bool

// startConcord starts the embedded core once per process. Registering
// the platform host needs it running (see registerPlatformHost), and a
// cold VPN restore registers before the engine's first Start.
func startConcord() error {
	if concordStarted {
		return nil
	}
	if C.cx_start() != 0 {
		return errors.New("concord 内核启动失败")
	}
	concordStarted = true
	return nil
}

func ensureConcordSession() error {
	if err := startConcord(); err != nil {
		return err
	}
	rpcMu.Lock()
	opened := rpcSession != 0
	rpcMu.Unlock()
	if opened {
		return nil
	}
	session := C.cx_open()
	if session == 0 {
		return errors.New("concord 会话打开失败")
	}
	rpcMu.Lock()
	rpcSession = session
	rpcMu.Unlock()
	// A failed hello/init must not leave a half-open session behind: the
	// next start would skip hello and call core.init on a session concord
	// never accepted. Close and forget it so a retry starts clean.
	fail := func(err error) error {
		rpcMu.Lock()
		if rpcSession == session {
			rpcSession = 0
		}
		rpcMu.Unlock()
		C.concord_close(session)
		return err
	}
	if err := rpcCall("core.hello", map[string]any{
		"protocol": map[string]int{"min": 1, "max": 1},
		"client":   map[string]string{"name": "Clash-X", "version": "1"},
	}); err != nil {
		return fail(err)
	}
	dir, err := concordHome(hostHome)
	if err != nil {
		return fail(err)
	}
	if err := rpcCall("core.init", map[string]string{"home": dir}); err != nil {
		return fail(err)
	}
	return nil
}

// androidEngine drives libconcord in-process. The host controller proxies
// concord's externalController, exactly as on desktop.
type androidEngine struct {
	fd        int
	client    *engineClient
	running   bool
	tunActive bool
}

func newAndroidEngine(fd int) *androidEngine { return &androidEngine{fd: fd} }

func (e *androidEngine) bind(client *engineClient) { e.client = client }

func (e *androidEngine) applyConfig(cfg *RuntimeConfig) error {
	payload, err := enginePayload(cfg.Payload, hostHome, e.client.addr, e.client.secret)
	if err != nil {
		return err
	}
	// The mixed port may have been reselected for this start; the saved
	// YAML keeps the request, the engine file carries the choice.
	if cfg.MixedPort > 0 {
		payload, err = rewriteMixedPort(payload, cfg.MixedPort)
		if err != nil {
			return err
		}
	}
	dir, err := concordHome(hostHome)
	if err != nil {
		return err
	}
	root, err := storage.OpenExistingRoot(dir)
	if err != nil {
		return err
	}
	defer root.Close()
	if err := storage.WriteAtomic(root, ".cx-runtime.yaml", strings.NewReader(string(payload)), 0o600); err != nil {
		return err
	}
	return rpcCall("config.apply", map[string]any{
		"source": map[string]any{
			"whole": map[string]any{
				"path": filepath.Join(dir, ".cx-runtime.yaml"),
				"host": map[string]string{
					"externalController": e.client.addr,
					"secret":             e.client.secret,
				},
			},
		},
	})
}

func (e *androidEngine) Start(cfg *RuntimeConfig) (err error) {
	// Any part-started state is torn down on failure: listeners left bound
	// in-process would make the next start misread its own mixed port as
	// occupied by someone else.
	defer func() {
		if err != nil {
			e.Stop()
		}
	}()
	if err = ensureConcordSession(); err != nil {
		return err
	}
	if err = e.applyConfig(cfg); err != nil {
		return err
	}
	if err = rpcCall("engine.start", map[string]any{}); err != nil {
		return err
	}
	e.running = true
	if e.fd > 0 {
		handle := C.concord_adopt_fd(C.int32_t(e.fd))
		if handle == 0 {
			return errors.New("concord 接管 VPN 描述符失败")
		}
		// cfg.IPv6 mirrors the VpnService builder: when it added the v6
		// address/DNS, concord must hear about both (see tunStartParams).
		if err = rpcCall("tun.start", tunStartParams(uint64(handle), cfg.IPv6)); err != nil {
			return err
		}
		e.tunActive = true
	}
	// Push the underlying system DNS (and default interface/gateway) once
	// now: concord's system:// nameservers otherwise stay empty until the
	// first network change, and append-system profiles fail DNS until then.
	e.networkUpdate(false)
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	return e.client.ready(ctx)
}

func (e *androidEngine) Apply(cfg *RuntimeConfig) error {
	if !e.running {
		return e.Start(cfg)
	}
	return e.applyConfig(cfg)
}

func (e *androidEngine) Patch(p RuntimePatch) error {
	params := map[string]any{}
	if p.Mode != nil {
		params["mode"] = *p.Mode
	}
	if p.MixedPort != nil {
		params["mixedPort"] = *p.MixedPort
	}
	if p.AllowLan != nil {
		params["allowLan"] = *p.AllowLan
	}
	if p.BindAddress != nil {
		params["bindAddress"] = *p.BindAddress
	}
	if len(params) == 0 {
		return errors.New("不支持的配置变更")
	}
	return rpcCall("config.patch", params)
}

func (e *androidEngine) NetworkChanged(string) { e.networkUpdate(true) }

func (e *androidEngine) networkUpdate(interfaceChanged bool) {
	var systemDNS, networkInfo string
	if host := currentPlatformHost(); host != nil {
		if host.SystemDNS != nil {
			systemDNS = host.SystemDNS()
		}
		if host.NetworkInfo != nil {
			networkInfo = host.NetworkInfo()
		}
	}
	_ = rpcCall("network.update", networkUpdateParams(systemDNS, networkInfo, interfaceChanged))
}

func (e *androidEngine) Stop() bool {
	if e.tunActive {
		_ = rpcCall("tun.stop", map[string]any{})
		e.tunActive = false
	}
	if e.running {
		_ = rpcCall("engine.stop", map[string]any{})
		e.running = false
	}
	return true
}
