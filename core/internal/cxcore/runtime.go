package cxcore

import (
	"errors"
	"fmt"
	"net/netip"
	"strings"
	"sync"

	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/listener"
	"github.com/metacubex/mihomo/tunnel"
)

// All operations on the process-wide Mihomo runtime run under coreMu's write
// lock. Only the last verified configuration is a valid rollback target.
type runtimeState struct {
	// The network coordinator is joined under coreMu during shutdown. Its
	// callback must never acquire coreMu, but cannot race executor.ApplyConfig.
	changes sync.Mutex
	active  *config.Config
	dns     *dnsListener
}

var (
	errListener = errors.New("监听器未就绪")
	errPublish  = errors.New("无法保存配置")
)

func normalizeBind(g *config.General) error {
	if !g.AllowLan {
		return nil
	}
	switch g.BindAddress {
	case "localhost":
		g.BindAddress = "127.0.0.1"
	case "", "*":
		g.BindAddress = "*"
	default:
		host := g.BindAddress
		if strings.HasPrefix(host, "[") && strings.HasSuffix(host, "]") {
			host = host[1 : len(host)-1]
		}
		ip, err := netip.ParseAddr(host)
		if err != nil {
			return errors.New("bind-address 必须为 IP 地址、localhost 或 *")
		}
		g.BindAddress = ip.String()
		// The pinned Mihomo listener concatenates the host and port itself.
		if ip.Is6() {
			g.BindAddress = "[" + ip.String() + "]"
		}
	}
	return nil
}

// GetGeneral omits settings (e.g. custom routing and filtering options).
// Preserve the parsed configuration, including providers, and overlay only
// the values that can change independently on a live session.
func (s *runtimeState) snapshot() config.Config {
	full := *s.active
	g := *full.General
	g.Mode = tunnel.Mode()
	g.Tun = listener.LastTunConf
	full.General = &g
	return full
}

func (s *runtimeState) replace(next *config.Config, publish func() error) error {
	s.changes.Lock()
	defer s.changes.Unlock()
	if err := normalizeBind(next.General); err != nil {
		return err
	}
	previous := s.snapshot()
	if err := preflightListeners(&previous, next); err != nil {
		return fmt.Errorf("%w: %v", errListener, err)
	}
	err := s.applyConfig(next)
	if err == nil {
		err = verifyAndPublish(next, publish)
	}
	if err != nil {
		if rollback := s.applyConfig(&previous); rollback != nil {
			recordExitProxy(nil, nil)
			return fmt.Errorf("%w: %v", errRestoreRuntime, rollback)
		}
		return s.restored(&previous, err)
	}
	s.accept(next)
	return nil
}

func verifyAndPublish(cfg *config.Config, publish func() error) error {
	if err := checkListeners(cfg, true); err != nil {
		return fmt.Errorf("%w: %v", errListener, err)
	}
	if publish != nil {
		if err := publish(); err != nil {
			return fmt.Errorf("%w: %v", errPublish, err)
		}
	}
	return nil
}

func (s *runtimeState) accept(cfg *config.Config) {
	s.active = cfg
	recordExitProxy(cfg.General, cfg.Users)
}

func (s *runtimeState) restored(previous *config.Config, cause error) error {
	if err := checkListeners(previous, true); err != nil {
		recordExitProxy(nil, nil)
		return fmt.Errorf("%w: %v", errRestoreRuntime, err)
	}
	s.accept(previous)
	return cause
}

// A mode switch must not reload providers or recycle established connections.
type runtimePatch struct {
	Mode *tunnel.TunnelMode `json:"mode"`
	Tun  *struct {
		Enable *bool `json:"enable"`
	} `json:"tun"`
	MixedPort   *int    `json:"mixed-port"`
	AllowLan    *bool   `json:"allow-lan"`
	BindAddress *string `json:"bind-address"`
}

func (p runtimePatch) movesListener() bool {
	return p.MixedPort != nil || p.AllowLan != nil || p.BindAddress != nil
}

func (p runtimePatch) valid() bool {
	if p.Tun != nil && p.Tun.Enable == nil {
		return false
	}
	return p.Mode != nil || p.Tun != nil || p.movesListener()
}

func (s *runtimeState) patch(p runtimePatch, publish func() error) error {
	s.changes.Lock()
	defer s.changes.Unlock()
	before := s.snapshot()
	g := *before.General
	if p.Mode != nil {
		g.Mode = *p.Mode
	}
	if p.Tun != nil {
		g.Tun.Enable = *p.Tun.Enable
	}
	if p.MixedPort != nil {
		g.MixedPort = *p.MixedPort
	}
	if p.AllowLan != nil {
		g.AllowLan = *p.AllowLan
	}
	if p.BindAddress != nil {
		g.BindAddress = *p.BindAddress
	}
	next := before
	next.General = &g
	if p.movesListener() {
		if err := normalizeBind(&g); err != nil {
			return err
		}
		if err := preflightListeners(&before, &next); err != nil {
			return fmt.Errorf("%w: %v", errListener, err)
		}
	}
	apply := func(value *config.General) {
		if p.movesListener() {
			listener.SetAllowLan(value.AllowLan)
			listener.SetBindAddress(value.BindAddress)
			listener.ReCreateHTTP(value.Port, tunnel.Tunnel)
			listener.ReCreateSocks(value.SocksPort, tunnel.Tunnel)
			listener.ReCreateRedir(value.RedirPort, tunnel.Tunnel)
			listener.ReCreateTProxy(value.TProxyPort, tunnel.Tunnel)
			listener.ReCreateMixed(value.MixedPort, tunnel.Tunnel)
		}
		if p.Tun != nil {
			listener.ReCreateTun(value.Tun, tunnel.Tunnel)
		}
		if p.Mode != nil {
			tunnel.SetMode(value.Mode)
		}
	}
	apply(&g)
	if err := verifyAndPublish(&next, publish); err != nil {
		apply(before.General)
		return s.restored(&before, err)
	}
	s.accept(&next)
	return nil
}
