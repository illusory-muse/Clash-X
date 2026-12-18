package cxcore

import (
	"sync"

	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/hub/route"
	"github.com/metacubex/mihomo/listener"
	LC "github.com/metacubex/mihomo/listener/config"
	"github.com/metacubex/mihomo/tunnel"
)

var stopMu sync.Mutex

// StopAll tears down every inbound listener, the TUN adapter and the external
// controller. Mihomo supports being configured again afterwards, which the
// Android service relies on when the VPN is toggled repeatedly.
func StopAll() {
	stopMu.Lock()
	defer stopMu.Unlock()

	listener.ReCreateHTTP(0, tunnel.Tunnel)
	listener.ReCreateSocks(0, tunnel.Tunnel)
	listener.ReCreateRedir(0, tunnel.Tunnel)
	listener.ReCreateTProxy(0, tunnel.Tunnel)
	listener.ReCreateMixed(0, tunnel.Tunnel)
	listener.ReCreateShadowSocks("", tunnel.Tunnel)
	listener.ReCreateVmess("", tunnel.Tunnel)
	listener.ReCreateTuic(LC.TuicServer{}, tunnel.Tunnel)
	listener.Cleanup()
	// Reset the cached TUN options so a later start creates a fresh adapter.
	listener.LastTunConf = LC.Tun{}
	route.ReCreateServer(&route.Config{})
	executor.Shutdown()
}
