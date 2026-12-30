package cxcore

import (
	"context"
	"errors"
	"fmt"
	"net/netip"
	"testing"

	"github.com/metacubex/mihomo/component/resolver"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

var errRecordedDial = errors.New("recorded dial")

type recordingProxy struct {
	C.Proxy
	dialed   bool
	packeted bool
}

func (p *recordingProxy) DialContext(context.Context, *C.Metadata) (C.Conn, error) {
	p.dialed = true
	return nil, errRecordedDial
}

func (p *recordingProxy) ListenPacketContext(context.Context, *C.Metadata) (C.PacketConn, error) {
	p.packeted = true
	return nil, errRecordedDial
}

func TestIPv6GuardProxy(t *testing.T) {
	for _, tc := range []struct {
		name     string
		metadata *C.Metadata
		blocked  bool
	}{
		{"IPv6 destination", &C.Metadata{DstIP: netip.MustParseAddr("2001:db8::1")}, true},
		{"IPv6 host", &C.Metadata{Host: "2001:db8::1"}, true},
		{"bracketed IPv6 host", &C.Metadata{Host: "[2001:db8::1]"}, true},
		{"IPv4 destination", &C.Metadata{DstIP: netip.MustParseAddr("192.0.2.1")}, false},
		{"IPv4-mapped destination", &C.Metadata{DstIP: netip.MustParseAddr("::ffff:192.0.2.1")}, false},
		{"domain host", &C.Metadata{Host: "example.test"}, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			for _, packet := range []bool{false, true} {
				recorded := &recordingProxy{}
				guard := ipv6GuardProxy{Proxy: recorded}
				var err error
				if packet {
					_, err = guard.ListenPacketContext(context.Background(), tc.metadata)
				} else {
					_, err = guard.DialContext(context.Background(), tc.metadata)
				}
				if tc.blocked {
					if !errors.Is(err, resolver.ErrIPv6Disabled) || recorded.dialed || recorded.packeted {
						t.Fatalf("packet=%t: err=%v dialed=%t packeted=%t", packet, err, recorded.dialed, recorded.packeted)
					}
					continue
				}
				if !errors.Is(err, errRecordedDial) || !recorded.dialed && !recorded.packeted {
					t.Fatalf("packet=%t: allowed target did not dial: %v", packet, err)
				}
			}
		})
	}
}

func TestRuntimeIPv6GuardFollowsPolicy(t *testing.T) {
	for _, ipv6 := range []bool{false, true} {
		t.Run(fmt.Sprint(ipv6), func(t *testing.T) {
			startTestCore(t, fmt.Sprintf("ipv6: %t\nmode: direct\nproxy-groups: [{name: Proxy, type: select, proxies: [DIRECT]}]\nrules: ['MATCH,DIRECT']", ipv6))
			for _, name := range []string{"DIRECT", "GLOBAL", "Proxy"} {
				proxy := tunnel.Proxies()[name]
				if _, guarded := proxy.(ipv6GuardProxy); guarded == ipv6 {
					t.Fatalf("%s guarded=%t with ipv6=%t", name, guarded, ipv6)
				}
				if ipv6 {
					continue
				}
				if name == "Proxy" && (proxy.Type() != C.Selector || proxy.Unwrap(nil, false).Name() != "DIRECT") {
					t.Fatalf("wrapped group lost its selector behavior: %v", proxy.Unwrap(nil, false))
				}
				metadata := &C.Metadata{NetWork: C.TCP, DstIP: netip.MustParseAddr("2001:db8::1"), DstPort: 443}
				if _, err := proxy.DialContext(context.Background(), metadata); !errors.Is(err, resolver.ErrIPv6Disabled) {
					t.Fatalf("%s TCP: %v", name, err)
				}
				metadata.NetWork = C.UDP
				if _, err := proxy.ListenPacketContext(context.Background(), metadata); !errors.Is(err, resolver.ErrIPv6Disabled) {
					t.Fatalf("%s UDP: %v", name, err)
				}
			}
		})
	}
}
