package cxcore

import (
	"context"
	"fmt"
	"io"
	"net"
	"slices"
	"strings"

	"github.com/metacubex/mihomo/constant"
	custom "github.com/metacubex/mihomo/listener/inbound"
)

// PatchInboundListeners only logs startup failures. A checkedInbound belongs
// to one apply attempt and captures those errors synchronously.
type checkedInbound struct {
	constant.InboundListener
	err error
}

func (l *checkedInbound) Listen(tunnel constant.Tunnel) error {
	// These upstream listeners append sockets to slices that survive Close.
	// Start from the options each time, including when restoring a snapshot.
	var next constant.InboundListener
	switch opt := l.Config().(type) {
	case *custom.MixedOption:
		next, l.err = custom.NewMixed(opt)
	case *custom.HTTPOption:
		next, l.err = custom.NewHTTP(opt)
	case *custom.SocksOption:
		next, l.err = custom.NewSocks(opt)
	case *custom.RedirOption:
		next, l.err = custom.NewRedir(opt)
	case *custom.TProxyOption:
		next, l.err = custom.NewTProxy(opt)
	case *custom.TunnelOption:
		next, l.err = custom.NewTunnel(opt)
	case *custom.SudokuOption:
		next, l.err = custom.NewSudoku(opt)
	}
	if l.err != nil {
		return l.err
	}
	if next != nil {
		l.InboundListener = next
	}
	l.err = listenInbound(l.InboundListener, tunnel)
	if l.err != nil && next != nil {
		// Only the slice-backed adapters can be closed after partial startup.
		// Other adapters don't have a server until Listen succeeds.
		_ = next.Close()
	}
	return l.err
}

// Return the protocols and a public listen option only when an adapter can
// fail after a bind without returning a closable listener. In particular,
// mixed, HTTP and SOCKS configure TLS after binding even a single TCP socket.
func inboundSockets(l constant.InboundListener) (tcp, udp bool, option *custom.BaseOption) {
	reserve := func(base *custom.BaseOption, afterBind bool) *custom.BaseOption {
		if afterBind || strings.Contains(l.RawAddress(), ",") {
			return base
		}
		return nil
	}
	withTLS := func(base *custom.BaseOption, cert, auth, ca, key string) *custom.BaseOption {
		return reserve(base, cert != "" || auth != "" || ca != "" || key != "")
	}
	switch opt := l.Config().(type) {
	case *custom.HTTPOption:
		return true, false, withTLS(&opt.BaseOption, opt.Certificate, opt.ClientAuthType, opt.ClientAuthCert, opt.RealityConfig.PrivateKey)
	case *custom.MixedOption:
		return true, opt.UDP, withTLS(&opt.BaseOption, opt.Certificate, opt.ClientAuthType, opt.ClientAuthCert, opt.RealityConfig.PrivateKey)
	case *custom.SocksOption:
		return true, opt.UDP, withTLS(&opt.BaseOption, opt.Certificate, opt.ClientAuthType, opt.ClientAuthCert, opt.RealityConfig.PrivateKey)
	case *custom.Hysteria2RealmServerOption:
		return true, false, reserve(&opt.BaseOption, false)
	case *custom.AnyTLSOption:
		return true, false, reserve(&opt.BaseOption, !opt.AllowInsecure)
	case *custom.VlessOption:
		return true, false, reserve(&opt.BaseOption, !opt.AllowInsecure)
	case *custom.TrojanOption:
		return true, false, reserve(&opt.BaseOption, !opt.AllowInsecure)
	case *custom.TuicOption:
		return false, true, &opt.BaseOption // NewServer can fail after ListenPacket
	case *custom.Hysteria2Option:
		return false, true, reserve(&opt.BaseOption, false)
	case *custom.ShadowQuicOption:
		return false, true, &opt.BaseOption // NewServer can fail after ListenPacket
	case *custom.ShadowSocksOption:
		return !opt.KcpTun.Enable, opt.UDP || opt.KcpTun.Enable, reserve(&opt.BaseOption, opt.UDP && !opt.KcpTun.Enable)
	case *custom.VmessOption:
		return !opt.MKCPConfig.Enable, opt.MKCPConfig.Enable, reserve(&opt.BaseOption, opt.MekyaConfig.Enable)
	case *custom.RedirOption, *custom.SudokuOption, *custom.SnellOption:
		return true, false, nil
	case *custom.TProxyOption:
		return true, opt.UDP, nil
	case *custom.TunnelOption:
		return slices.Contains(opt.Network, "tcp"), slices.Contains(opt.Network, "udp"), nil
	case *custom.MieruOption:
		return opt.Transport == "TCP", opt.Transport == "UDP", nil
	default:
		// Other adapters select transports internally. Defer to the real bind.
		return true, true, nil
	}
}

// Some multi-port constructors start serving each socket immediately and
// return no closable server when a later bind fails. Reserve the entire set
// through Mihomo's listen config before any accept loop can start.
func listenInbound(l constant.InboundListener, tunnel constant.Tunnel) error {
	tcp, udp, opt := inboundSockets(l)
	if opt == nil {
		return l.Listen(tunnel)
	}
	sockets := &reservedSockets{tcp: make(map[string]net.Listener), udp: make(map[string]net.PacketConn)}
	defer sockets.close()
	lc := opt.ListenConfig()
	for addr := range strings.SplitSeq(l.RawAddress(), ",") {
		if sockets.tcp[addr] != nil || sockets.udp[addr] != nil {
			return fmt.Errorf("监听地址重复: %s", addr)
		}
		if tcp {
			s, err := lc.Listen(context.Background(), "tcp", addr)
			if err != nil {
				return err
			}
			sockets.tcp[addr] = s
		}
		if udp {
			s, err := lc.ListenPacket(context.Background(), "udp", addr)
			if err != nil {
				return err
			}
			sockets.udp[addr] = s
		}
	}
	// Restore the option before returning so Config.Equal remains stable.
	original := opt.ListenConfigForAPI
	opt.ListenConfigForAPI = sockets
	defer func() { opt.ListenConfigForAPI = original }()
	if err := l.Listen(tunnel); err != nil {
		return err
	}
	sockets.claimed = nil // the live server now owns only the sockets it requested
	return nil
}

type reservedSockets struct {
	tcp     map[string]net.Listener
	udp     map[string]net.PacketConn
	claimed []io.Closer
}

func (s *reservedSockets) Listen(_ context.Context, network, address string) (net.Listener, error) {
	if network != "tcp" || s.tcp[address] == nil {
		return nil, fmt.Errorf("未预留 %s 地址 %s", network, address)
	}
	l := s.tcp[address]
	delete(s.tcp, address)
	s.claimed = append(s.claimed, l)
	return l, nil
}

func (s *reservedSockets) ListenPacket(_ context.Context, network, address string) (net.PacketConn, error) {
	if network != "udp" || s.udp[address] == nil {
		return nil, fmt.Errorf("未预留 %s 地址 %s", network, address)
	}
	l := s.udp[address]
	delete(s.udp, address)
	s.claimed = append(s.claimed, l)
	return l, nil
}

func (s *reservedSockets) close() {
	for _, l := range s.claimed {
		_ = l.Close()
	}
	for _, l := range s.tcp {
		_ = l.Close()
	}
	for _, l := range s.udp {
		_ = l.Close()
	}
}
