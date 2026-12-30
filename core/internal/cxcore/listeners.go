package cxcore

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"reflect"
	"strconv"
	"strings"

	"github.com/metacubex/mihomo/adapter/inbound"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/listener"
	custom "github.com/metacubex/mihomo/listener/inbound"
	"github.com/metacubex/mihomo/transport/socks5"
	"github.com/metacubex/mihomo/tunnel"
)

// Mihomo derives the TUN IPv4 address from dns.fake-ip-range. Pin the range
// to the engine default so profile switches and live TUN toggles keep a
// stable address.
func stabilizeFakeIPRange(raw *config.RawConfig) {
	raw.DNS.FakeIPRange = config.DefaultRawConfig().DNS.FakeIPRange
}

// hostSupportsIPv6 mirrors Mihomo's system IPv6 check so TUN interface
// address handling matches ParseRawConfig.
func hostSupportsIPv6() bool {
	if skip, _ := strconv.ParseBool(os.Getenv("SKIP_SYSTEM_IPV6_CHECK")); skip {
		return true
	}
	addrs, err := net.InterfaceAddrs()
	if err != nil {
		return true
	}
	for _, addr := range addrs {
		if prefix, err := netip.ParsePrefix(addr.String()); err == nil {
			if ip := prefix.Addr().Unmap(); ip.Is6() && ip.IsGlobalUnicast() {
				return true
			}
		}
	}
	return false
}

// Mihomo's top-level PatchTunnel ignores bind errors. After Mihomo validates
// the proxy references, use its equivalent checked inbound for each forward.
func parseWithListeners(raw *config.RawConfig) (*config.Config, error) {
	stabilizeFakeIPRange(raw)
	cfg, err := config.ParseRawConfig(raw)
	if err != nil {
		return nil, err
	}
	if cfg.General.Tun.Enable && cfg.General.IPv6 && cfg.General.Tun.FileDescriptor == 0 && hostSupportsIPv6() {
		// Only enable TUN IPv6 when the profile enables IPv6 and the host has
		// a usable IPv6 address. Keep the interface address stable across
		// IPv6-enabled profiles; switching between ipv6 true/false may rebuild
		// TUN, which is acceptable. Android VpnService owns its descriptor and
		// currently installs only IPv4 routes, so fd-based TUN stays IPv4-only.
		cfg.General.Tun.Inet6Address = config.DefaultRawConfig().Tun.Inet6Address
	}
	prepareSelectors(cfg.Proxies)
	for _, l := range cfg.Listeners {
		if opt, ok := l.Config().(*custom.TunnelOption); ok {
			if err := validateForward(opt.Network, opt.Target); err != nil {
				return nil, err
			}
		}
	}
	for _, t := range cfg.Tunnels {
		host, _, err := net.SplitHostPort(t.Address)
		port := listenPort(t.Address)
		if err != nil || port == 0 {
			return nil, errors.New("端口转发监听地址无效")
		}
		if err := validateForward(t.Network, t.Target); err != nil {
			return nil, err
		}
		if host == "localhost" {
			host = "127.0.0.1"
		}
		for _, proto := range t.Network {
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

// Tunnel listeners in 1.19.35 parse their destination only after opening the
// socket. Validate both forms of forwarding before handing over any ports.
func validateForward(network []string, target string) error {
	if socks5.ParseAddr(target) == nil || listenPort(target) == 0 {
		return errors.New("端口转发目标地址无效")
	}
	if len(network) == 0 {
		return errors.New("端口转发协议无效")
	}
	for _, proto := range network {
		if proto != "tcp" && proto != "udp" {
			return errors.New("端口转发协议无效")
		}
	}
	return nil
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
	// ApplyConfig always refreshes proxies, rules, TUN and custom listeners.
	// Its force flag also republishes the process-wide access lists read by
	// active handshakes. Leave those alone during a rules-only reload.
	refreshInbound := !reflect.DeepEqual(from.General.Inbound, to.General.Inbound)
	return s.applyConfig(to, refreshInbound)
}

func (s *runtimeState) applyConfig(cfg *config.Config, refreshInbound bool) error {
	applying := *cfg
	dns := *cfg.DNS
	dns.Listen = ""
	applying.DNS = &dns
	applying.Listeners = make(map[string]constant.InboundListener, len(cfg.Listeners))
	for name, l := range cfg.Listeners {
		applying.Listeners[name] = &checkedInbound{InboundListener: l}
	}
	executor.ApplyConfig(&applying, refreshInbound)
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

func preflightListeners(previous, next *config.Config) error {
	// ReCreateTProxy reports the TCP port even when a custom UDP inbound
	// took the same address earlier in this apply. Both protocols are required.
	if port := next.General.TProxyPort; port != 0 {
		addr := inboundAddress(next.General, port)
		for _, l := range next.Listeners {
			for a := range strings.SplitSeq(l.RawAddress(), ",") {
				if overlaps(a, addr) {
					return fmt.Errorf("TProxy 端口 %d 与自定义监听器冲突", port)
				}
			}
		}
	}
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
			tcp, udp, _ := inboundSockets(l)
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

// A failed UDP bind may leave a closed TCP handle (mixed) or a live TCP
// listener (TProxy). Probe both without opening a client connection.
func listenerReady(g *config.General, in requiredPort) error {
	addr := inboundAddress(g, in.port)
	if probeSockets(addr, true, false) == nil {
		return fmt.Errorf("%s TCP 端口 %d 未监听", in.name, in.port)
	}
	if probeSockets(addr, false, true) == nil {
		return fmt.Errorf("%s UDP 端口 %d 未监听", in.name, in.port)
	}
	return nil
}
