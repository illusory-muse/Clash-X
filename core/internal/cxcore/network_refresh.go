package cxcore

import (
	"github.com/metacubex/mihomo/component/iface"
	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/log"
	"github.com/sirupsen/logrus"
)

func refreshNetworkState(reason string, hook func()) {
	if hook != nil {
		hook()
	}
	iface.FlushCache()
	resolver.ClearCache()
	resolver.ResetConnection()
	log.Infoln("[ClashX] network changed (%s), refreshed interface cache, DNS cache and resolver connections", reason)
}

// NotifyNetworkChanged is called by platform adapters (including Android JNI).
func NotifyNetworkChanged(reason string) {
	coreMu.RLock()
	ctrl := currentController
	coreMu.RUnlock()
	if ctrl == nil {
		logrus.Debugln("[ClashX] ignore network change: core is not running")
		return
	}
	ctrl.network.Trigger(reason)
}
