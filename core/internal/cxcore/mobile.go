package cxcore

import (
	"bytes"
	"errors"
	"fmt"
	"net"
	"path/filepath"
	"strings"

	"clashx/core/internal/policy"
	"clashx/core/internal/storage"
)

const (
	localSnapshot        = "\x00CX1 local\n"
	subscriptionSnapshot = "\x00CX1 subscription\n"
	// decodeRuntime enforces the YAML limit after removing the service header.
	maxMobileSnapshot = maxControllerBody + len(subscriptionSnapshot)
)

// ReadMobileRuntimeFile allows room for the origin tag on saved VPN snapshots.
func ReadMobileRuntimeFile(name string) ([]byte, error) {
	return storage.ReadStartup(name, int64(maxMobileSnapshot), false)
}

// MobileConfig is a parsed Android runtime plus its host bindings.
type MobileConfig struct {
	cfg        *RuntimeConfig
	controller string
	secret     string
	fd         int
}

// MixedPort is the listener port the engine will use.
func (m *MobileConfig) MixedPort() int { return m.cfg.MixedPort }

// ParseMobileConfig binds the controller and the current VpnService descriptor
// in memory, without writing it back to the reusable runtime file.
func ParseMobileConfig(data []byte, controller, secret string, fd int) (*MobileConfig, error) {
	coreMu.Lock()
	defer coreMu.Unlock()
	if err := canStartLocked(); err != nil {
		return nil, err
	}
	return parseMobileConfig(data, controller, secret, fd)
}

func parseMobileConfig(data []byte, controller, secret string, fd int) (*MobileConfig, error) {
	if fd != 0 && fd <= 2 {
		return nil, fmt.Errorf("无效的 VPN 文件描述符: %d", fd)
	}
	// The VPN worker frames each snapshot before publication. NUL cannot be a
	// YAML scalar prefix; never take an origin from the imported document.
	payload, local := bytes.CutPrefix(data, []byte(localSnapshot))
	if !local {
		var ok bool
		payload, ok = bytes.CutPrefix(data, []byte(subscriptionSnapshot))
		if !ok {
			return nil, errInvalidProfiles
		}
	}
	cfg, err := decodeRuntime(payload)
	if err != nil {
		return nil, err
	}
	if !local && (!validSubscriptionHost(cfg) ||
		!mobileSubscriptionPolicy().ValidRuntimeProviders(cfg.ProxyProvider, cfg.RuleProvider)) {
		return nil, errInvalidProfiles
	}
	// The TUN descriptor belongs to one native start, not the saved YAML.
	cfg.Tun.Enable = false
	cfg.Tun.FileDescriptor = 0
	if err := validateRuntime(cfg, hostHome); err != nil {
		return nil, err
	}
	return &MobileConfig{cfg: cfg, controller: controller, secret: secret, fd: fd}, nil
}

func mobileSubscriptionPolicy() policy.Subscription {
	return policy.Subscription{
		// validateRuntime also checks reserved names and symlinks.
		AllowFile: filepath.IsLocal,
		AllowURL: func(raw string) bool {
			u, err := policy.ParseSubscriptionURL(raw)
			return err == nil && !strings.HasSuffix(u.Host, ":")
		},
	}
}

// SelectMobileMixedPort runs only for a new engine, including VPN recovery.
// The reusable YAML always contains the request, never this choice.
func SelectMobileMixedPort(m *MobileConfig) error {
	cfg := m.cfg
	if err := normalizeBind(cfg); err != nil {
		return err
	}
	if cfg.MixedPort < 1 || cfg.MixedPort > 65535 {
		cfg.MixedPort = 7890
	}
	reserved := map[int]bool{cfg.Port: true, cfg.SocksPort: true, cfg.RedirPort: true, cfg.TProxyPort: true}
	reserved[listenPort(m.controller)] = true
	if cfg.DNS.Enable {
		reserved[listenPort(cfg.DNS.Listen)] = true
	}
	if !reserved[cfg.MixedPort] && probePort(inboundAddress(cfg, cfg.MixedPort)) == nil {
		return nil
	}
	for range 16 {
		tcp, err := net.Listen("tcp", inboundAddress(cfg, 0))
		if err != nil {
			return err
		}
		port := tcp.Addr().(*net.TCPAddr).Port
		if !reserved[port] {
			udp, err := net.ListenPacket("udp", inboundAddress(cfg, port))
			if err == nil {
				_ = udp.Close()
				_ = tcp.Close()
				cfg.MixedPort = port
				return nil
			}
		}
		_ = tcp.Close()
	}
	return errors.New("找不到可用的 TCP/UDP 混合代理端口")
}

func probePort(address string) error {
	tcp, err := net.Listen("tcp", address)
	if err != nil {
		return err
	}
	defer tcp.Close()
	udp, err := net.ListenPacket("udp", address)
	if err != nil {
		return err
	}
	return udp.Close()
}

// ApplyMobileConfig starts the embedded concord engine and host controller.
func ApplyMobileConfig(m *MobileConfig, networkHook func()) error {
	coreMu.Lock()
	defer coreMu.Unlock()
	if err := canStartLocked(); err != nil {
		return err
	}
	var eng Engine
	if !engineFactoryOverridden {
		eng = newAndroidEngine(m.fd)
	}
	if err := startCoreLocked(m.cfg, m.controller, m.secret, true, networkHook, nil, eng); err != nil {
		return err
	}
	currentController.tunActive = m.fd != 0
	return nil
}

// ErrMobileReloadRejected guarantees the previous configuration is still
// authoritative. Other errors require the host to invalidate this engine.
var ErrMobileReloadRejected = errors.New("配置重载失败，未应用")

// ReloadMobileConfig runs only on the VpnService worker. The TUN descriptor
// stays with the engine; applying YAML must not close it.
func ReloadMobileConfig(name string) error {
	coreMu.Lock()
	defer coreMu.Unlock()
	ctrl := currentController
	if ctrl == nil || !ctrl.mobile {
		return errors.New("Android 内核尚未启动")
	}
	if ctrl.runtime.uncertain {
		return errRestoreRuntime
	}
	if name == "" {
		return ErrMobileReloadRejected
	}
	data, err := readConfigPath(name, int64(maxMobileSnapshot))
	if err != nil {
		return ErrMobileReloadRejected
	}
	active := ctrl.runtime.active
	if err := ctrl.interruptDownloads(); err != nil {
		return ErrMobileReloadRejected
	}
	mobile, err := parseMobileConfig(data, "", "", 0)
	if err != nil {
		return ErrMobileReloadRejected
	}
	cfg := mobile.cfg
	// Publish the new request for the next real start, but do not move a live
	// listener. Mirror the runtime YAML builder for duplicate managed ports.
	cfg.MixedPort = active.MixedPort
	for _, port := range []*int{&cfg.Port, &cfg.SocksPort, &cfg.RedirPort, &cfg.TProxyPort} {
		if *port == cfg.MixedPort {
			*port = 0
		}
	}
	if err := ctrl.runtime.replace(cfg, nil); err != nil {
		if errors.Is(err, errRestoreRuntime) {
			return err
		}
		return ErrMobileReloadRejected
	}
	return nil
}
