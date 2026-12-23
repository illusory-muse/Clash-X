package cxcore

import (
	"bufio"
	"net"
	"time"
	_ "unsafe"

	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/hub/route"
	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel/statistic"

	"clashx/core/internal/netrefresh"
	"clashx/core/internal/telemetry"
)

//go:linkname wsUpgrade github.com/metacubex/mihomo/hub/route.wsUpgrade
func wsUpgrade(r *http.Request, w http.ResponseWriter) (conn net.Conn, rw *bufio.ReadWriter, err error)

func handleNetworkEvents(w http.ResponseWriter, r *http.Request) {
	coreMu.RLock()
	ctrl := currentController
	coreMu.RUnlock()
	if ctrl == nil || r.Context().Err() != nil {
		writeJSONError(w, r, http.StatusServiceUnavailable, "内核正在停止或尚未启动")
		return
	}
	revision, events, cancel := ctrl.network.Subscribe()
	defer cancel()
	serveStream(w, r, events, netrefresh.Event{Revision: revision}, func(event netrefresh.Event) any { return event })
}

func handleTrafficStream(w http.ResponseWriter, r *http.Request) {
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	serveStream(w, r, tick.C, nil, func(time.Time) any {
		manager := statistic.DefaultManager
		up, down := manager.Now()
		totalUp, totalDown := manager.Total()
		return route.Traffic{Up: up, Down: down, UpTotal: totalUp, DownTotal: totalDown}
	})
}

func handleLogStream(w http.ResponseWriter, r *http.Request) {
	sub := log.Subscribe()
	defer log.UnSubscribe(sub)
	// Mihomo publishes under a lock. Drain until unsubscribe even if a slow
	// reader fills the display queue, so neither logging nor shutdown can stall.
	events := make(chan route.Log, 1024)
	go func() {
		defer close(events)
		for event := range sub {
			if event.LogLevel < log.INFO {
				continue
			}
			select {
			case events <- route.Log{Type: event.Type(), Payload: event.Payload}:
			default:
			}
		}
	}()
	serveStream(w, r, events, nil, func(event route.Log) any { return event })
}

func serveStream[T any](w http.ResponseWriter, r *http.Request, events <-chan T, initial any, sample func(T) any) {
	conn, rw, err := wsUpgrade(r, w)
	if err != nil {
		return
	}
	telemetry.Serve(r.Context(), conn, rw.Reader, events, initial, sample)
}
