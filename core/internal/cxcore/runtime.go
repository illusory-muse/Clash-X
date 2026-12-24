package cxcore

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"strings"
	"sync"
	"time"

	"clashx/core/internal/application"
)

// All operations on the engine run under coreMu's write lock. Only the last
// verified configuration is a valid rollback target.
type runtimeState struct {
	changes   sync.Mutex
	engine    Engine
	client    *engineClient
	active    *RuntimeConfig
	uncertain bool
	web       bool
}

var (
	errListener = errors.New("监听器未就绪")
	errPublish  = application.ErrPublish
)

func normalizeBind(cfg *RuntimeConfig) error {
	if !cfg.AllowLan {
		return nil
	}
	switch cfg.BindAddress {
	case "localhost":
		cfg.BindAddress = "127.0.0.1"
	case "", "*":
		cfg.BindAddress = "*"
	default:
		host := strings.Trim(cfg.BindAddress, "[]")
		ip, err := netip.ParseAddr(host)
		if err != nil {
			return errors.New("bind-address 必须为 IP 地址、localhost 或 *")
		}
		cfg.BindAddress = ip.String()
	}
	return nil
}

func (s *runtimeState) replace(next *RuntimeConfig, publish func() error) error {
	s.changes.Lock()
	defer s.changes.Unlock()
	if s.uncertain {
		return errRestoreRuntime
	}
	if err := normalizeBind(next); err != nil {
		return err
	}
	if err := preflightListeners(s.active, next); err != nil {
		return fmt.Errorf("%w: %v", errListener, err)
	}
	// Concord refusing a profile is a rejected configuration, not a host
	// failure; the previous runtime stays authoritative.
	apply := func(_, to *RuntimeConfig) error {
		if err := s.engine.Apply(to); err != nil {
			return fmt.Errorf("%w: %v", errInvalidProfiles, err)
		}
		return nil
	}
	return s.change(apply).Commit(s.active, next, publish)
}

func (s *runtimeState) change(apply func(from, to *RuntimeConfig) error) application.RuntimeChange[*RuntimeConfig] {
	return application.RuntimeChange[*RuntimeConfig]{
		Apply: apply,
		Verify: func(cfg *RuntimeConfig) error {
			if err := s.verify(cfg); err != nil {
				return fmt.Errorf("%w: %v", errListener, err)
			}
			return nil
		},
		Accept: func(cfg *RuntimeConfig) {
			s.active = cfg
			recordExitProxy(cfg)
		},
		Invalidate: func() {
			s.uncertain = true
			recordExitProxy(nil)
		},
	}
}

// verify confirms concord reports the applied general settings and every
// required listener accepts. A Web host without a TUN device must still
// expose the console for repair, so TUN is only required off Web.
func (s *runtimeState) verify(cfg *RuntimeConfig) error {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	general, err := s.client.general(ctx)
	if err != nil {
		return err
	}
	if cfg.MixedPort > 0 && general.MixedPort != cfg.MixedPort {
		return fmt.Errorf("mixed-port 未生效（期望 %d，实际 %d）", cfg.MixedPort, general.MixedPort)
	}
	if !s.web && cfg.Tun.Enable && !general.Tun.Enable {
		return errors.New("TUN 未就绪")
	}
	return checkListeners(cfg)
}

// A mode switch must not reload providers or recycle established connections.
type RuntimePatch struct {
	Mode *string `json:"mode"`
	Tun  *struct {
		Enable *bool `json:"enable"`
	} `json:"tun"`
	MixedPort   *int    `json:"mixed-port"`
	AllowLan    *bool   `json:"allow-lan"`
	BindAddress *string `json:"bind-address"`
}

func (p RuntimePatch) movesListener() bool {
	return p.MixedPort != nil || p.AllowLan != nil || p.BindAddress != nil
}

func (p RuntimePatch) valid() bool {
	if p.Tun != nil && p.Tun.Enable == nil {
		return false
	}
	if p.Mode != nil && !validMode(*p.Mode) {
		return false
	}
	return p.Mode != nil || p.Tun != nil || p.movesListener()
}

func validMode(mode string) bool {
	switch strings.ToLower(mode) {
	case "rule", "global", "direct":
		return true
	}
	return false
}

func (p RuntimePatch) appliedTo(before *RuntimeConfig) *RuntimeConfig {
	next := before.clone()
	if p.Mode != nil {
		next.Mode = strings.ToLower(*p.Mode)
	}
	if p.Tun != nil {
		next.Tun.Enable = *p.Tun.Enable
	}
	if p.MixedPort != nil {
		next.MixedPort = *p.MixedPort
	}
	if p.AllowLan != nil {
		next.AllowLan = *p.AllowLan
	}
	if p.BindAddress != nil {
		next.BindAddress = *p.BindAddress
	}
	return next
}

func (s *runtimeState) patch(p RuntimePatch, publish func() error) error {
	s.changes.Lock()
	defer s.changes.Unlock()
	if s.uncertain {
		return errRestoreRuntime
	}
	if p.Mode != nil {
		mode := strings.ToLower(*p.Mode)
		p.Mode = &mode
	}
	if p.MixedPort != nil && (*p.MixedPort < 0 || *p.MixedPort > 65535) {
		return fmt.Errorf("%w: mixed-port 超出范围", errListener)
	}
	next := p.appliedTo(s.active)
	if p.movesListener() {
		if err := normalizeBind(next); err != nil {
			return err
		}
		if err := preflightListeners(s.active, next); err != nil {
			return fmt.Errorf("%w: %v", errListener, err)
		}
	}
	// Rollback of a patch is the inverse patch, not a full reload.
	inverse := inversePatch(p, s.active)
	apply := func(from, to *RuntimeConfig) error {
		patch := inverse
		if to == next {
			patch = p
		}
		if err := s.engine.Patch(patch); err != nil {
			return fmt.Errorf("%w: %v", errListener, err)
		}
		return nil
	}
	return s.change(apply).Commit(s.active, next, publish)
}

func inversePatch(p RuntimePatch, before *RuntimeConfig) RuntimePatch {
	var inverse RuntimePatch
	if p.Mode != nil {
		mode := before.Mode
		inverse.Mode = &mode
	}
	if p.Tun != nil {
		enable := before.Tun.Enable
		inverse.Tun = &struct {
			Enable *bool `json:"enable"`
		}{Enable: &enable}
	}
	if p.MixedPort != nil {
		port := before.MixedPort
		inverse.MixedPort = &port
	}
	if p.AllowLan != nil {
		allow := before.AllowLan
		inverse.AllowLan = &allow
	}
	if p.BindAddress != nil {
		bind := before.BindAddress
		inverse.BindAddress = &bind
	}
	return inverse
}

// inboundAddress is where a general inbound listener binds.
func inboundAddress(cfg *RuntimeConfig, port int) string {
	host := "127.0.0.1"
	if cfg.AllowLan {
		switch strings.Trim(cfg.BindAddress, "[]") {
		case "", "*", "0.0.0.0":
			host = "0.0.0.0"
		case "::":
			host = "::"
		default:
			host = strings.Trim(cfg.BindAddress, "[]")
		}
	}
	return net.JoinHostPort(host, fmt.Sprint(port))
}

func requiredPorts(cfg *RuntimeConfig) []int {
	var ports []int
	for _, port := range []int{cfg.MixedPort, cfg.Port, cfg.SocksPort, cfg.RedirPort, cfg.TProxyPort} {
		if port > 0 {
			ports = append(ports, port)
		}
	}
	return ports
}

// preflightListeners refuses a change whose new inbound ports are already
// bound by something else, before the running configuration is touched.
func preflightListeners(previous, next *RuntimeConfig) error {
	owned := map[string]bool{}
	if previous != nil {
		for _, port := range requiredPorts(previous) {
			owned[inboundAddress(previous, port)] = true
		}
	}
	for _, port := range requiredPorts(next) {
		address := inboundAddress(next, port)
		if owned[address] {
			continue
		}
		ln, err := net.Listen("tcp", address)
		if err != nil {
			return fmt.Errorf("端口 %d 已被占用", port)
		}
		_ = ln.Close()
		// Mixed and SOCKS listeners also bind UDP on the same port.
		if port == next.MixedPort || port == next.SocksPort {
			udp, err := net.ListenPacket("udp", address)
			if err != nil {
				return fmt.Errorf("端口 %d 已被占用", port)
			}
			_ = udp.Close()
		}
	}
	return nil
}

func checkListeners(cfg *RuntimeConfig) error {
	for _, port := range requiredPorts(cfg) {
		address := inboundAddress(cfg, port)
		host, _, _ := net.SplitHostPort(address)
		if host == "0.0.0.0" {
			host = "127.0.0.1"
		} else if host == "::" {
			host = "::1"
		}
		conn, err := net.DialTimeout("tcp", net.JoinHostPort(host, fmt.Sprint(port)), 3*time.Second)
		if err != nil {
			return fmt.Errorf("端口 %d 未监听", port)
		}
		_ = conn.Close()
	}
	return nil
}

func listenPort(address string) int {
	_, port, err := net.SplitHostPort(address)
	if err != nil {
		return 0
	}
	var value int
	if _, err := fmt.Sscan(port, &value); err != nil {
		return 0
	}
	return value
}
