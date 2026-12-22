package cxcore

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"path/filepath"
	"reflect"
	"strings"

	"github.com/metacubex/mihomo/adapter/inbound"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/listener"
)

const (
	localSnapshot        = "\x00CX1 local\n"
	subscriptionSnapshot = "\x00CX1 subscription\n"
	// decodeRuntime enforces the YAML limit after removing the service header.
	maxMobileSnapshot = maxControllerBody + len(subscriptionSnapshot)
)

// ReadMobileRuntimeFile allows room for the origin tag on saved VPN snapshots.
func ReadMobileRuntimeFile(name string) ([]byte, error) {
	return readStartupFile(name, int64(maxMobileSnapshot), false)
}

// A saved VPN from before source-tagged snapshots may need local permissions.
// Only the app's private catalog (outside the provider root) can grant them.
func savedLocalProfile(runtime *config.RawConfig) bool {
	data, err := readStartupFile(filepath.Join(constant.Path.HomeDir(), "..", "profiles-v2.json"), maxProfilesFile, false)
	if err != nil {
		return false
	}
	var catalog struct {
		Version  int    `json:"version"`
		ActiveID string `json:"activeProfileId"`
		Profiles []struct {
			ID      string  `json:"id"`
			URL     *string `json:"url"`
			RawYAML string  `json:"rawYaml"`
		} `json:"profiles"`
	}
	if json.Unmarshal(data, &catalog) != nil || catalog.Version != 2 || catalog.ActiveID == "" {
		return false
	}
	var selected string
	for _, p := range catalog.Profiles {
		if p.ID != catalog.ActiveID {
			continue
		}
		if selected != "" || p.URL == nil || *p.URL != "" || p.RawYAML == "" || len(p.RawYAML) > maxProfileYAML {
			return false
		}
		selected = p.RawYAML
	}
	// The temporary local fallback may have changed the catalog selection.
	// Compare the saved profile, excluding only app-managed runtime overrides.
	source, err := decodeRuntime([]byte(selected))
	if err != nil {
		return false
	}
	source.Mode, source.MixedPort, source.Tun = runtime.Mode, runtime.MixedPort, runtime.Tun
	source.IPv6, source.LogLevel, source.UnifiedDelay = runtime.IPv6, runtime.LogLevel, runtime.UnifiedDelay
	source.ExternalController, source.ExternalControllerTLS, source.ExternalControllerUnix, source.ExternalControllerPipe, source.Secret = "", "", "", "", ""
	for _, port := range []*int{&source.Port, &source.SocksPort, &source.RedirPort, &source.TProxyPort} {
		if *port == runtime.MixedPort {
			*port = 0
		}
	}
	source.DNS.Enable, source.DNS.EnhancedMode, source.DNS.FakeIPRange = runtime.DNS.Enable, runtime.DNS.EnhancedMode, runtime.DNS.FakeIPRange
	source.DNS.DefaultNameserver, source.DNS.NameServer = runtime.DNS.DefaultNameserver, runtime.DNS.NameServer
	return reflect.DeepEqual(source, runtime)
}

// ParseMobileConfig binds the controller and the current VpnService descriptor
// in memory, without writing it back to the reusable runtime file.
func ParseMobileConfig(data []byte, controller, secret string, fd int) (*config.Config, error) {
	if fd != 0 && fd <= 2 {
		return nil, fmt.Errorf("无效的 VPN 文件描述符: %d", fd)
	}
	// The VPN worker frames each snapshot before publication. NUL cannot be a
	// YAML scalar prefix; never take an origin from the imported document.
	data, local := bytes.CutPrefix(data, []byte(localSnapshot))
	data, subscription := bytes.CutPrefix(data, []byte(subscriptionSnapshot))
	if local && subscription {
		return nil, errInvalidProfiles
	}
	raw, err := decodeRuntime(data)
	if err != nil {
		return nil, err
	}
	defaults := config.DefaultRawConfig()
	allowed := local || (validSubscriptionHost(raw, defaults) && validSubscriptionProviders(raw, validMobileProvider)) ||
		(!subscription && savedLocalProfile(raw))
	if !allowed {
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
	return parseWithListeners(raw)
}

func validMobileProvider(source providerSource) bool {
	switch source.kind {
	case "file":
		// validateRuntime also checks reserved names and symlinks.
		return strings.TrimSpace(source.path) != "" && filepath.IsLocal(source.path)
	case "http":
		u, err := ParseSubscriptionURL(source.url)
		return err == nil && !strings.HasSuffix(u.Host, ":")
	default:
		return false
	}
}

// SelectMobileMixedPort runs only for a new engine, including VPN recovery.
// The reusable YAML always contains the request, never this choice. Apply still
// checks all listeners before and after Mihomo takes ownership of the sockets.
func SelectMobileMixedPort(cfg *config.Config) error {
	g := cfg.General
	if err := normalizeBind(g); err != nil {
		return err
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
	return startCore(cfg, true, networkHook, "", nil)
}

// ReloadMobileConfig runs only on the VpnService worker. The sole owner of
// the detached fd is the current listener; applying YAML must not close it.
func ReloadMobileConfig(name string) error {
	coreMu.Lock()
	defer coreMu.Unlock()
	ctrl := currentController
	if ctrl == nil || !ctrl.mobile {
		return errors.New("Android 内核尚未启动")
	}
	data, err := readConfigPath(name, int64(maxMobileSnapshot))
	if err != nil {
		return errors.New("无法读取待应用的配置")
	}
	active := ctrl.runtime.active
	tun := listener.LastTunConf
	cfg, err := ParseMobileConfig(data, active.Controller.ExternalController, active.Controller.Secret, tun.FileDescriptor)
	if err != nil {
		return errors.New("配置无效，已保留原配置")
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
			return errors.New("旧配置恢复失败，请重新连接内核")
		}
		return errors.New("配置或端口不可用，已保留原配置")
	}
	return nil
}
