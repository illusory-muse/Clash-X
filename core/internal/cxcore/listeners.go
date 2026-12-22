package cxcore

import (
	"context"
	"errors"
	"fmt"
	"net"
	"strconv"
	"strings"

	"github.com/metacubex/mihomo/adapter/inbound"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/listener"
)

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
	name string
	port int
	udp  bool
}

func requiredPorts(g *config.General) []requiredPort {
	return []requiredPort{
		{"混合代理", g.MixedPort, true}, {"HTTP", g.Port, false},
		{"SOCKS", g.SocksPort, true}, {"Redir", g.RedirPort, false},
		{"TProxy", g.TProxyPort, true},
	}
}

// Check both protocols before handing sockets to Mihomo. Its mixed listener
// can retain a closed TCP handle if UDP binding fails partway through apply.
func probePort(address string, udp bool) error {
	lc := inbound.NewListenConfig()
	if udp {
		packet, err := lc.ListenPacket(context.Background(), "udp", address)
		if err != nil {
			return fmt.Errorf("UDP: %w", err)
		}
		defer packet.Close()
	}
	tcp, err := lc.Listen(context.Background(), "tcp", address)
	if err != nil {
		return fmt.Errorf("TCP: %w", err)
	}
	return tcp.Close()
}

func preflightListeners(previous, next *config.Config) error {
	g := next.General
	occupied := make(map[int]bool)
	if previous != nil {
		for _, in := range requiredPorts(previous.General) {
			occupied[in.port] = true
		}
	}
	seen := make(map[int]bool)
	for _, in := range requiredPorts(g) {
		if in.port == 0 {
			continue
		}
		if in.port < 0 || in.port > 65535 || seen[in.port] {
			return fmt.Errorf("%s 端口 %d 无效或重复", in.name, in.port)
		}
		seen[in.port] = true
		if !occupied[in.port] {
			if err := probePort(inboundAddress(g, in.port), in.udp); err != nil {
				return fmt.Errorf("%s 端口 %d 无法监听: %w", in.name, in.port, err)
			}
		}
	}
	if dns := next.DNS; dns != nil && dns.Enable && dns.Listen != "" && (previous == nil || !previous.DNS.Enable || previous.DNS.Listen != dns.Listen) {
		_, p, err := net.SplitHostPort(dns.Listen)
		port, portErr := strconv.Atoi(p)
		if err != nil || portErr != nil || port < 1 || port > 65535 || seen[port] {
			return errors.New("DNS 端口无效或与代理端口冲突")
		}
		if err := probePort(dns.Listen, true); err != nil {
			return fmt.Errorf("DNS 无法监听: %w", err)
		}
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
