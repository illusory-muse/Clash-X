package cxcore

import (
	"context"
	"errors"
	"fmt"
	"net"
	"strconv"

	"github.com/metacubex/mihomo/adapter/inbound"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/listener"
)

// Match Mihomo's bind address without resolving profile-supplied hostnames.
func mixedAddress(g *config.General) string {
	host := "127.0.0.1"
	if g.AllowLan && g.BindAddress != "localhost" {
		host = g.BindAddress
		if host == "*" {
			host = ""
		}
	}
	return host + ":" + strconv.Itoa(g.MixedPort)
}

// Mihomo v1.19.35 closes the TCP listener on a failed UDP bind but keeps its
// pointer. Reject occupied UDP ports before apply to avoid a second Close.
func checkMixedUDP(g *config.General) error {
	if g.MixedPort == 0 {
		return nil
	}
	probe, err := inbound.NewListenConfig().ListenPacket(context.Background(), "udp", mixedAddress(g))
	if err != nil {
		return fmt.Errorf("混合代理 UDP 端口 %d 无法监听：%w", g.MixedPort, err)
	}
	return probe.Close()
}

func mixedDialAddress(g *config.General) string {
	addr, err := net.ResolveTCPAddr("tcp", mixedAddress(g))
	if err != nil {
		return mixedAddress(g)
	}
	if len(addr.IP) == 0 || addr.IP.IsUnspecified() {
		if len(addr.IP) != 0 && addr.IP.To4() == nil {
			addr.IP = net.IPv6loopback
		} else {
			addr.IP = net.IPv4(127, 0, 0, 1)
		}
	}
	return addr.String()
}

func checkListeners(cfg *config.Config, mobile bool) error {
	g := cfg.General
	if mobile && g.Tun.Enable && !listener.GetTunConf().Enable {
		return errors.New("VPN 启动失败：Mihomo 未能启动 TUN 监听")
	}
	if g.MixedPort == 0 {
		return nil
	}
	if err := mixedListenerReady(g); err != nil {
		return fmt.Errorf("混合代理端口 %d 未就绪，请检查 TCP 和 UDP 端口占用：%w", g.MixedPort, err)
	}
	return nil
}

// GetPorts keeps returning Address after Mihomo closes a listener whose UDP
// bind failed. Probe TCP bind instead of connecting: an accepted probe makes
// Mihomo's accept loop read its unsynchronized process-wide filters, which
// races under -race with the next config reload.
func mixedListenerReady(g *config.General) error {
	if listener.GetPorts().MixedPort != g.MixedPort {
		return fmt.Errorf("混合代理端口 %d 未监听", g.MixedPort)
	}
	probe, err := inbound.NewListenConfig().Listen(context.Background(), "tcp", mixedAddress(g))
	if err != nil {
		return nil
	}
	_ = probe.Close()
	return fmt.Errorf("混合代理端口 %d 未监听", g.MixedPort)
}
