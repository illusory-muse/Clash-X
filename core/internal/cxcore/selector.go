package cxcore

import (
	"context"
	"sync/atomic"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outboundgroup"
	C "github.com/metacubex/mihomo/constant"
	P "github.com/metacubex/mihomo/constant/provider"
)

// The controller can serialize user commands, but Mihomo routes new connections
// independently. Give each call an immutable choice without holding a lock
// across DNS, TCP or UDP I/O. In v1.19.36 Selector contains a *GroupBase and
// scalar options. Copies share the providers and their synchronized caches.
type liveSelector struct {
	*outboundgroup.GroupBase
	current atomic.Pointer[outboundgroup.Selector]
}

var (
	_ outboundgroup.ProxyGroup = (*liveSelector)(nil)
	_ outboundgroup.SelectAble = (*liveSelector)(nil)
)

// Install once, before the parsed configuration is published. Nested groups
// and GLOBAL already reference the same *adapter.Proxy, so retain its identity.
func prepareSelectors(proxies map[string]C.Proxy) {
	for _, p := range proxies {
		proxy, ok := p.(*adapter.Proxy)
		if !ok {
			continue
		}
		if group, ok := proxy.Adapter().(*outboundgroup.Selector); ok {
			live := &liveSelector{GroupBase: group.GroupBase}
			live.current.Store(group)
			proxy.ProxyAdapter = live
		}
	}
}

func (s *liveSelector) Set(name string) error {
	current := s.current.Load()
	previous := current.Now()
	next := *current
	if err := next.Set(name); err != nil {
		return err
	}
	s.current.Store(&next)
	if previous != name {
		closeGroupConnections(s.Name())
	}
	return nil
}

func (s *liveSelector) ForceSet(name string) {
	next := *s.current.Load()
	next.ForceSet(name)
	s.current.Store(&next)
}

func (s *liveSelector) Now() string                  { return s.current.Load().Now() }
func (s *liveSelector) Providers() []P.ProxyProvider { return s.current.Load().Providers() }
func (s *liveSelector) Proxies() []C.Proxy           { return s.current.Load().Proxies() }
func (s *liveSelector) SupportUDP() bool             { return s.current.Load().SupportUDP() }
func (s *liveSelector) MarshalJSON() ([]byte, error) { return s.current.Load().MarshalJSON() }

func (s *liveSelector) IsL3Protocol(metadata *C.Metadata) bool {
	return s.current.Load().IsL3Protocol(metadata)
}

func (s *liveSelector) Unwrap(metadata *C.Metadata, touch bool) C.Proxy {
	return s.current.Load().Unwrap(metadata, touch)
}

func (s *liveSelector) DialContext(ctx context.Context, metadata *C.Metadata) (C.Conn, error) {
	return s.current.Load().DialContext(ctx, metadata)
}

func (s *liveSelector) ListenPacketContext(ctx context.Context, metadata *C.Metadata) (C.PacketConn, error) {
	return s.current.Load().ListenPacketContext(ctx, metadata)
}
