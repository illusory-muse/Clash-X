package cxcore

import (
	"net"
	"sort"
	"strings"
	"time"

	"github.com/sirupsen/logrus"
)

// refreshNetworkState forwards a platform network change to the engine.
// The desktop concord subprocess watches routes itself; Android needs the
// explicit network.update with the underlying system DNS.
func refreshNetworkState(ctrl *controller, reason string, hook func()) {
	if hook != nil {
		hook()
	}
	ctrl.runtime.engine.NetworkChanged(reason)
	logrus.Infof("[ClashX] network changed (%s)", reason)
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

// startPlatformNetworkEvents polls interface addresses and reports changes
// for the /cx/network stream. Android delivers ConnectivityManager
// callbacks through JNI instead and never starts this.
func startPlatformNetworkEvents(notify func(string)) (func(), error) {
	done := make(chan struct{})
	go func() {
		previous := interfaceSnapshot()
		ticker := time.NewTicker(5 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-done:
				return
			case <-ticker.C:
				current := interfaceSnapshot()
				if current != previous {
					previous = current
					notify("system")
				}
			}
		}
	}()
	return func() { close(done) }, nil
}

func interfaceSnapshot() string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return ""
	}
	var parts []string
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, addr := range addrs {
			parts = append(parts, iface.Name+"="+addr.String())
		}
	}
	sort.Strings(parts)
	return strings.Join(parts, ",")
}
