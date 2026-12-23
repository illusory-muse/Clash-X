package cxcore

import (
	"sync"

	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/listener"
	LC "github.com/metacubex/mihomo/listener/config"
	mihomoNTP "github.com/metacubex/mihomo/ntp/ntp"
	"github.com/metacubex/mihomo/tunnel"
)

var coreMu sync.RWMutex

// StopAll tears down every inbound listener, the TUN adapter and the external
// controller. Mihomo supports being configured again afterwards, which the
// Android service relies on when the VPN is toggled repeatedly.
func StopAll() {
	StopForRestart()
}

// StopForRestart tells embedded hosts whether this process can safely run a
// new engine. A stuck outbound still holds references to Mihomo globals.
func StopForRestart() bool {
	coreMu.Lock()
	defer coreMu.Unlock()

	stopController()
	recordExitProxy(nil, nil)
	stopListeners()
	return canStartLocked() == nil
}

func stopListeners() {
	listener.PatchInboundListeners(nil, tunnel.Tunnel, true)
	listener.PatchTunnel(nil, tunnel.Tunnel)
	mihomoNTP.ReCreateNTPService("", 0, "", nil, false)
	listener.ReCreateHTTP(0, tunnel.Tunnel)
	listener.ReCreateSocks(0, tunnel.Tunnel)
	listener.ReCreateRedir(0, tunnel.Tunnel)
	listener.ReCreateTProxy(0, tunnel.Tunnel)
	listener.ReCreateMixed(0, tunnel.Tunnel)
	listener.ReCreateShadowSocks("", tunnel.Tunnel)
	listener.ReCreateVmess("", tunnel.Tunnel)
	listener.ReCreateTuic(LC.TuicServer{}, tunnel.Tunnel)
	listener.ReCreateTun(LC.Tun{}, tunnel.Tunnel)
	executor.Shutdown()
	tunnel.OnSuspend()
}
