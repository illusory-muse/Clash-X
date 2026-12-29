package cxcore

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net"
	"path/filepath"
	"strings"

	"github.com/metacubex/mihomo/adapter/inbound"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/listener"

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

// ParseMobileConfig binds the controller and the current VpnService descriptor
// in memory, without writing it back to the reusable runtime file.
func ParseMobileConfig(data []byte, controller, secret string, fd int) (*config.Config, error) {
	coreMu.Lock()
	defer coreMu.Unlock()
	if err := canStartLocked(); err != nil {
		return nil, err
	}
	return parseMobileConfig(data, controller, secret, fd)
}

func parseMobileConfig(data []byte, controller, secret string, fd int) (*config.Config, error) {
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
	raw, err := decodeRuntime(payload)
	if err != nil {
		return nil, err
	}
	defaults := config.DefaultRawConfig()
	if !local && (!validSubscriptionHost(raw, defaults) ||
		!mobileSubscriptionPolicy().ValidRuntimeProviders(raw.ProxyProvider, raw.RuleProvider)) {
		return nil, errInvalidProfiles
	}
	raw.Tun = defaults.Tun
	if err := validateRuntime(raw, constant.Path.HomeDir()); err != nil {
		return nil, err
	}
	raw.ExternalController = controller
	raw.Secret = secret
	raw.Tun.Enable = fd != 0
	raw.Tun.FileDescriptor = fd
	// Android installs routes through VpnService, not netlink.
	raw.Tun.AutoRoute = false
	raw.Tun.AutoDetectInterface = false
	raw.Tun.Stack = constant.TunMixed
	raw.Tun.DNSHijack = []string{"any:53"}
	cfg, err := parseWithListeners(raw)
	if err != nil {
		return nil, wrapConfigStartup(err)
	}
	return cfg, nil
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
// The reusable YAML always contains the request, never this choice. Apply still
// checks all listeners before and after Mihomo takes ownership of the sockets.
func SelectMobileMixedPort(cfg *config.Config) error {
	g := cfg.General
	if err := normalizeBind(g); err != nil {
		return wrapConfigStartup(err)
	}
	if g.MixedPort < 1 || g.MixedPort > 65535 {
		g.MixedPort = 7890
	}
	// These listeners have not bound their sockets yet.
	reserved := map[int]bool{g.Port: true, g.SocksPort: true, g.RedirPort: true, g.TProxyPort: true}
	reserved[listenPort(cfg.Controller.ExternalController)] = true
	if cfg.DNS.Enable {
		reserved[listenPort(cfg.DNS.Listen)] = true
	}
	for _, l := range cfg.Listeners {
		for address := range strings.SplitSeq(l.RawAddress(), ",") {
			if port := listenPort(address); port != 0 && overlaps(address, inboundAddress(g, port)) {
				reserved[port] = true
			}
		}
	}
	if !reserved[g.MixedPort] && probePort(inboundAddress(g, g.MixedPort), true) == nil {
		return nil
	}

	// Ask the OS for an ephemeral TCP port and hold it while checking UDP on
	// the same address. Do not fall back through other preferences or 7890.
	lc := inbound.NewListenConfig()
	ctx := context.Background()
	for range 16 {
		tcp, err := lc.Listen(ctx, "tcp", inboundAddress(g, 0))
		if err != nil {
			return err
		}
		port := tcp.Addr().(*net.TCPAddr).Port
		if !reserved[port] {
			udp, err := lc.ListenPacket(ctx, "udp", inboundAddress(g, port))
			if err == nil {
				_ = udp.Close()
				_ = tcp.Close()
				g.MixedPort = port
				return nil
			}
		}
		_ = tcp.Close()
	}
	return errors.New("找不到可用的 TCP/UDP 混合代理端口")
}

// ApplyMobileConfig checks the listener after the synchronous apply. Mihomo
// logs TUN initialization errors and disables the listener without returning an error.
func ApplyMobileConfig(cfg *config.Config, networkHook func()) error {
	coreMu.Lock()
	defer coreMu.Unlock()
	if err := canStartLocked(); err != nil {
		return err
	}
	return startCoreLocked(cfg, true, networkHook, nil)
}

// ErrMobileReloadRejected guarantees the previous configuration is still
// authoritative. Other errors require the host to invalidate this engine.
var ErrMobileReloadRejected = errors.New("配置重载失败，未应用")

// ReloadMobileConfig runs only on the VpnService worker. The sole owner of
// the detached fd is the current listener; applying YAML must not close it.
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
	tun := listener.LastTunConf
	if err := ctrl.interruptDownloads(); err != nil {
		return ErrMobileReloadRejected
	}
	cfg, err := parseMobileConfig(data, active.Controller.ExternalController, active.Controller.Secret, tun.FileDescriptor)
	if err != nil {
		return ErrMobileReloadRejected
	}
	// Publish the new request for the next real start, but do not move a live
	// listener. Mirror the runtime YAML builder for duplicate managed ports.
	g := cfg.General
	g.MixedPort = active.General.MixedPort
	for _, port := range []*int{&g.Port, &g.SocksPort, &g.RedirPort, &g.TProxyPort} {
		if *port == g.MixedPort {
			*port = 0
		}
	}
	// ReCreateTun compares its input against LastTunConf, not the options
	// normalized inside the running adapter. An exact match reuses the fd.
	cfg.General.Tun = tun
	if err := ctrl.runtime.replace(cfg, nil); err != nil {
		if errors.Is(err, errRestoreRuntime) {
			return err
		}
		return ErrMobileReloadRejected
	}
	return nil
}
