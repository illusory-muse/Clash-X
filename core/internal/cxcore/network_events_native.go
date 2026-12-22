//go:build (linux && !android) || windows || darwin

package cxcore

import (
	"sync/atomic"

	"github.com/metacubex/mihomo/log"
	tun "github.com/metacubex/sing-tun"
	"github.com/metacubex/sing/common/control"
)

// startPlatformNetworkEvents reuses Mihomo's sing-tun route/link watchers
// (netlink, winipcfg or the macOS route socket). The default-interface monitor
// filters unrelated route churn and reports address/flag changes on the
// selected egress interface; the initial snapshot is ignored.
func startPlatformNetworkEvents(notify func(string)) (func(), error) {
	raw, err := tun.NewNetworkUpdateMonitor(log.SingLogger)
	if err != nil {
		return nil, err
	}
	monitor, err := tun.NewDefaultInterfaceMonitor(raw, log.SingLogger, tun.DefaultInterfaceMonitorOptions{
		InterfaceFinder: control.NewDefaultInterfaceFinder(),
	})
	if err != nil {
		return nil, err
	}
	var ready atomic.Bool
	monitor.RegisterCallback(func(_ *control.Interface, _ int) {
		if ready.Load() {
			notify("system")
		}
	})
	if err := raw.Start(); err != nil {
		return nil, err
	}
	if err := monitor.Start(); err != nil {
		_ = raw.Close()
		return nil, err
	}
	ready.Store(true)
	return func() {
		_ = monitor.Close()
		_ = raw.Close()
	}, nil
}
