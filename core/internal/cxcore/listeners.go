package cxcore

import (
	"context"
	"errors"
	"fmt"
	"net"
	"strconv"
	"time"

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

func checkListeners(cfg *config.Config, mobile bool) error {
	g := cfg.General
	if mobile && g.Tun.Enable && !listener.GetTunConf().Enable {
		return errors.New("VPN 启动失败：Mihomo 未能启动 TUN 监听")
	}
	if g.MixedPort == 0 {
		return nil
	}
	if listener.GetPorts().MixedPort != g.MixedPort {
		return fmt.Errorf("混合代理 TCP 端口 %d 未就绪，请检查端口占用和绑定地址", g.MixedPort)
	}
	// A process may have claimed UDP between preflight and apply. GetPorts
	// alone cannot distinguish a closed listener from a working one.
	addr, err := net.ResolveTCPAddr("tcp", mixedAddress(g))
	if err != nil {
		return err
	}
	if len(addr.IP) == 0 || addr.IP.IsUnspecified() {
		if len(addr.IP) != 0 && addr.IP.To4() == nil {
			addr.IP = net.IPv6loopback
		} else {
			addr.IP = net.IPv4(127, 0, 0, 1)
		}
	}
	conn, err := net.DialTimeout("tcp", addr.String(), time.Second)
	if err != nil {
		return fmt.Errorf("混合代理端口 %d 未就绪，请检查 TCP 和 UDP 端口占用：%w", g.MixedPort, err)
	}
	_ = conn.Close()
	return nil
}
