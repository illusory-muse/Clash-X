package cxcore

import (
	"context"
	"net/netip"
	"slices"
	"strings"

	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
)

const ipv6BlockRule = "IP-CIDR6,::/0,REJECT,no-resolve"

// The profile's top-level ipv6 flag is the single policy switch. DNS IPv6
// follows it and IPv6 destinations are rejected before user rules when it is
// disabled. The TUN/VPN interface itself stays dual-stack.
func applyIPv6Policy(raw *config.RawConfig) {
	raw.DNS.IPv6 = raw.IPv6
	if raw.IPv6 {
		return
	}
	if len(raw.Rule) > 0 && raw.Rule[0] == ipv6BlockRule {
		return
	}
	raw.Rule = slices.Insert(raw.Rule, 0, ipv6BlockRule)
}

// Mihomo skips rule matching in global and direct mode, and some paths (for
// example DNS nameserver proxies) call a proxy without evaluating rules. Wrap
// every published proxy so no mode or path can dial an IPv6 destination.
type ipv6GuardProxy struct {
	C.Proxy
}

func isIPv6Target(metadata *C.Metadata) bool {
	if metadata.DstIP.Unmap().Is6() {
		return true
	}
	host := strings.Trim(metadata.Host, "[]")
	if host == "" {
		return false
	}
	ip, err := netip.ParseAddr(host)
	return err == nil && ip.Unmap().Is6()
}

func (p ipv6GuardProxy) DialContext(ctx context.Context, metadata *C.Metadata) (C.Conn, error) {
	if isIPv6Target(metadata) {
		return nil, resolver.ErrIPv6Disabled
	}
	return p.Proxy.DialContext(ctx, metadata)
}

func (p ipv6GuardProxy) ListenPacketContext(ctx context.Context, metadata *C.Metadata) (C.PacketConn, error) {
	if isIPv6Target(metadata) {
		return nil, resolver.ErrIPv6Disabled
	}
	return p.Proxy.ListenPacketContext(ctx, metadata)
}

func guardIPv6Proxies(proxies map[string]C.Proxy) {
	for name, proxy := range proxies {
		if proxy != nil {
			proxies[name] = ipv6GuardProxy{Proxy: proxy}
		}
	}
}
