package cxcore

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"slices"
	"strconv"
	"strings"

	"github.com/metacubex/mihomo/adapter/inbound"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/listener"
	custom "github.com/metacubex/mihomo/listener/inbound"
	"github.com/metacubex/mihomo/tunnel"
)

// Mihomo's top-level PatchTunnel ignores bind errors. After Mihomo validates
// the proxy references, use its equivalent checked inbound for each forward.
func parseWithListeners(raw *config.RawConfig) (*config.Config, error) {
	cfg, err := config.ParseRawConfig(raw)
	if err != nil {
		return nil, err
	}
	for _, t := range cfg.Tunnels {
		host, _, err := net.SplitHostPort(t.Address)
		port := listenPort(t.Address)
		if err != nil || port == 0 || len(t.Network) == 0 {
			return nil, errors.New("端口转发监听地址或协议无效")
		}
		if host == "localhost" {
			host = "127.0.0.1"
		}
		for _, proto := range t.Network {
			if proto != "tcp" && proto != "udp" {
				return nil, errors.New("端口转发协议无效")
			}
			key := "\x00forward/" + proto + "/" + t.Address
			if _, exists := cfg.Listeners[key]; exists {
				return nil, errors.New("端口转发地址重复")
			}
			l, err := custom.NewTunnel(&custom.TunnelOption{
				BaseOption: custom.BaseOption{Listen: host, Port: strconv.Itoa(port), SpecialProxy: t.Proxy},
				Network:    []string{proto}, Target: t.Target,
			})
			if err != nil {
				return nil, err
			}
			cfg.Listeners[key] = l
		}
	}
	cfg.Tunnels = nil
	return cfg, nil
}

// PatchInboundListeners only logs Listen errors. Capture them synchronously
// without rebinding unchanged listeners or probing ports owned by other apps.
type checkedInbound struct {
	constant.InboundListener
	err error
}

func (l *checkedInbound) Listen(tunnel constant.Tunnel) error {
	l.err = l.InboundListener.Listen(tunnel)
	if l.err != nil {
		// These multi-socket listeners retain partial binds on failure. Other
		// types may have no underlying server until Listen succeeds.
		switch l.InboundListener.(type) {
		case *custom.Mixed, *custom.HTTP, *custom.Socks, *custom.Redir, *custom.TProxy, *custom.Tunnel, *custom.Sudoku:
			_ = l.Close()
		}
	}
	return l.err
}

// Mihomo binds custom listeners before the standard ones and removes obsolete
// names last. Retire displaced sockets first, in either direction of a swap.
func (s *runtimeState) handoff(from, to *config.Config) error {
	if l := s.dns; l != nil && !l.matches(to.DNS) && needsDNSPort(to, l.address) {
		s.stopDNS()
	}
	before := requiredPorts(from.General)
	for i, next := range requiredPorts(to.General) {
		old := before[i]
		if old.port != 0 && inboundAddress(from.General, old.port) != inboundAddress(to.General, next.port) {
			old.rebind(0, tunnel.Tunnel)
		}
	}
	if len(from.Listeners) != 0 {
		keep := make(map[string]constant.InboundListener)
		for name, old := range from.Listeners {
			if next := to.Listeners[name]; next != nil && old.Config().Equal(next.Config()) {
				keep[name] = old
			}
		}
		listener.PatchInboundListeners(keep, tunnel.Tunnel, true)
	}
	return s.applyConfig(to)
}

func (s *runtimeState) applyConfig(cfg *config.Config) error {
	applying := *cfg
	dns := *cfg.DNS
	dns.Listen = ""
	applying.DNS = &dns
	applying.Listeners = make(map[string]constant.InboundListener, len(cfg.Listeners))
	for name, l := range cfg.Listeners {
		applying.Listeners[name] = &checkedInbound{InboundListener: l}
	}
	executor.ApplyConfig(&applying, true)
	for _, l := range applying.Listeners {
		if l.(*checkedInbound).err != nil {
			return fmt.Errorf("%w: 自定义监听器启动失败", errListener)
		}
	}
	if err := s.applyDNS(cfg.DNS); err != nil {
		return fmt.Errorf("%w: DNS 无法监听: %v", errListener, err)
	}
	return nil
}

func inboundAddress(g *config.General, port int) string {
	host := "127.0.0.1"
	if g.AllowLan && g.BindAddress != "localhost" {
		host = strings.Trim(g.BindAddress, "[]")
		if host == "*" {
			host = ""
		}
	}
	return net.JoinHostPort(host, strconv.Itoa(port))
}

type requiredPort struct {
	name   string
	port   int
	udp    bool
	rebind func(int, constant.Tunnel)
}

func requiredPorts(g *config.General) []requiredPort {
	return []requiredPort{
		{"混合代理", g.MixedPort, true, listener.ReCreateMixed},
		{"HTTP", g.Port, false, listener.ReCreateHTTP},
		{"SOCKS", g.SocksPort, true, listener.ReCreateSocks},
		{"Redir", g.RedirPort, false, listener.ReCreateRedir},
		{"TProxy", g.TProxyPort, true, listener.ReCreateTProxy},
	}
}

// Check both protocols before handing sockets to Mihomo. Its mixed listener
// can retain a closed TCP handle if UDP binding fails partway through apply.
func probePort(address string, udp bool) error {
	return probeSockets(address, true, udp)
}

func probeSockets(address string, tcp, udp bool) error {
	lc := inbound.NewListenConfig()
	if udp {
		packet, err := lc.ListenPacket(context.Background(), "udp", address)
		if err != nil {
			return fmt.Errorf("UDP: %w", err)
		}
		defer packet.Close()
	}
	if tcp {
		listener, err := lc.Listen(context.Background(), "tcp", address)
		if err != nil {
			return fmt.Errorf("TCP: %w", err)
		}
		return listener.Close()
	}
	return nil
}

func listenPort(address string) int {
	_, text, err := net.SplitHostPort(address)
	if err != nil {
		return 0
	}
	port, err := strconv.ParseUint(text, 10, 16)
	if err != nil {
		return 0
	}
	return int(port)
}

// Retain the old DNS service through provider loading unless a new listener
// needs its sockets before ApplyConfig returns.
func needsDNSPort(cfg *config.Config, address string) bool {
	g := cfg.General
	for _, in := range requiredPorts(g) {
		if in.port != 0 && overlaps(inboundAddress(g, in.port), address) {
			return true
		}
	}
	for _, l := range cfg.Listeners {
		for a := range strings.SplitSeq(l.RawAddress(), ",") {
			if overlaps(a, address) {
				return true
			}
		}
	}
	// Mihomo decodes the embedded server URLs only during apply.
	return g.TuicServer.Enable || g.ShadowSocksConfig != "" || g.VmessConfig != ""
}

// A wildcard can cover both address families; the final bind is authoritative.
func overlaps(a, b string) bool {
	if listenPort(a) != listenPort(b) {
		return false
	}
	host := func(address string) netip.Addr {
		h, _, _ := net.SplitHostPort(address)
		if h == "localhost" {
			h = "127.0.0.1"
		}
		if h == "" {
			return netip.IPv6Unspecified()
		}
		ip, _ := netip.ParseAddr(h)
		return ip.Unmap()
	}
	x, y := host(a), host(b)
	return x.IsValid() && y.IsValid() && (x == y || x.IsUnspecified() || y.IsUnspecified())
}

func inboundProtocols(cfg constant.InboundConfig) (tcp, udp bool) {
	switch opt := cfg.(type) {
	case *custom.HTTPOption, *custom.RedirOption, *custom.SudokuOption, *custom.Hysteria2RealmServerOption,
		*custom.AnyTLSOption, *custom.VlessOption, *custom.TrojanOption:
		return true, false
	case *custom.TuicOption, *custom.Hysteria2Option, *custom.ShadowQuicOption:
		return false, true
	case *custom.MixedOption:
		return true, opt.UDP
	case *custom.SocksOption:
		return true, opt.UDP
	case *custom.TProxyOption:
		return true, opt.UDP
	case *custom.TunnelOption:
		return slices.Contains(opt.Network, "tcp"), slices.Contains(opt.Network, "udp")
	default:
		// Other adapters select transports internally. Defer to the real bind.
		return true, true
	}
}

func preflightListeners(previous, next *config.Config) error {
	type binding struct {
		address  string
		tcp, udp bool
	}
	owned := make(map[int][]binding)
	add := func(address string, tcp, udp bool) {
		port := listenPort(address)
		owned[port] = append(owned[port], binding{address, tcp, udp})
	}
	if previous != nil {
		for _, in := range requiredPorts(previous.General) {
			if in.port != 0 {
				add(inboundAddress(previous.General, in.port), true, in.udp || in.port == previous.General.RedirPort)
			}
		}
		if d := previous.DNS; d.Enable && d.Listen != "" {
			add(d.Listen, true, true)
		}
		for name, l := range previous.Listeners {
			if keep := next.Listeners[name]; keep != nil && l.Config().Equal(keep.Config()) {
				continue
			}
			tcp, udp := inboundProtocols(l.Config())
			for address := range strings.SplitSeq(l.RawAddress(), ",") {
				add(address, tcp, udp)
			}
		}
	}
	seen := make(map[int]bool)
	check := func(name, address string, port int, udp bool) error {
		if port < 1 || port > 65535 || seen[port] {
			return fmt.Errorf("%s 端口 %d 无效或重复", name, port)
		}
		seen[port] = true
		tcp := true
		for _, old := range owned[port] {
			if overlaps(old.address, address) {
				tcp = tcp && !old.tcp
				udp = udp && !old.udp
			}
		}
		if err := probeSockets(address, tcp, udp); err != nil {
			return fmt.Errorf("%s 端口 %d 无法监听: %w", name, port, err)
		}
		return nil
	}
	for _, in := range requiredPorts(next.General) {
		if in.port != 0 {
			if err := check(in.name, inboundAddress(next.General, in.port), in.port, in.udp); err != nil {
				return err
			}
		}
	}
	if d := next.DNS; d.Enable && d.Listen != "" {
		return check("DNS", d.Listen, listenPort(d.Listen), true)
	}
	return nil
}

func checkListeners(cfg *config.Config, requireTun bool) error {
	g := cfg.General
	if requireTun && g.Tun.Enable != listener.GetTunConf().Enable {
		return errors.New("TUN 状态未生效，请检查虚拟网卡及权限")
	}
	ports := listener.GetPorts()
	actual := [...]int{ports.MixedPort, ports.Port, ports.SocksPort, ports.RedirPort, ports.TProxyPort}
	for i, in := range requiredPorts(g) {
		if actual[i] != in.port {
			return fmt.Errorf("%s 端口 %d 未就绪", in.name, in.port)
		}
	}
	if g.TuicServer.Enable != listener.GetTuicConf().Enable || (g.ShadowSocksConfig != "") != (ports.ShadowSocksConfig != "") || (g.VmessConfig != "") != (ports.VmessConfig != "") {
		return errors.New("附加代理监听器未就绪")
	}
	for _, in := range requiredPorts(g) {
		if in.udp && in.port != 0 {
			if err := listenerReady(g, in); err != nil {
				return err
			}
		}
	}
	return nil
}

// GetPorts keeps returning Address after a failed UDP bind. A real accepted
// probe would race with Mihomo's unsynchronized inbound filters on reload.
func listenerReady(g *config.General, in requiredPort) error {
	probe, err := inbound.NewListenConfig().Listen(context.Background(), "tcp", inboundAddress(g, in.port))
	if err != nil {
		return nil
	}
	_ = probe.Close()
	return fmt.Errorf("%s端口 %d 未监听", in.name, in.port)
}
