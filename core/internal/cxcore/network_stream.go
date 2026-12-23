package cxcore

import (
	"bufio"
	"encoding/json"
	"io"
	"net"
	"time"
	_ "unsafe"

	"github.com/gobwas/ws"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/hub/route"
	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel/statistic"

	"clashx/core/internal/netrefresh"
)

//go:linkname wsUpgrade github.com/metacubex/mihomo/hub/route.wsUpgrade
func wsUpgrade(r *http.Request, w http.ResponseWriter) (conn net.Conn, rw *bufio.ReadWriter, err error)

func writeFrame(conn net.Conn, frame ws.Frame) error {
	if err := conn.SetWriteDeadline(time.Now().Add(5 * time.Second)); err != nil {
		return err
	}
	return ws.WriteFrame(conn, frame)
}

func writeEvent(conn net.Conn, event any) error {
	payload, err := json.Marshal(event)
	if err != nil {
		return err
	}
	return writeFrame(conn, ws.NewTextFrame(payload))
}

// This stream is push-only. Only masked control frames (up to 125 bytes)
// are expected from the client. All writes belong to the event loop.
func readControls(reader io.Reader, replies chan<- ws.Frame, done <-chan struct{}) {
	defer close(replies)
	for {
		h, err := ws.ReadHeader(reader)
		if err != nil || !h.OpCode.IsControl() || ws.CheckHeader(h, ws.StateServerSide) != nil {
			return
		}
		payload := make([]byte, h.Length)
		if _, err := io.ReadFull(reader, payload); err != nil {
			return
		}
		ws.Cipher(payload, h.Mask, 0)
		var reply ws.Frame
		switch h.OpCode {
		case ws.OpPong:
			continue
		case ws.OpPing:
			reply = ws.NewPongFrame(payload)
		case ws.OpClose:
			if len(payload) == 1 || (len(payload) > 1 && ws.CheckCloseFrameData(ws.ParseCloseFrameData(payload)) != nil) {
				return
			}
			reply = ws.NewCloseFrame(payload)
		}
		select {
		case replies <- reply:
		case <-done:
			return
		}
		if h.OpCode == ws.OpClose {
			return
		}
	}
}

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

// Process control frames even when there is no next sample (e.g. idle logs).
func serveStream[T any](w http.ResponseWriter, r *http.Request, events <-chan T, initial any, sample func(T) any) {
	conn, rw, err := wsUpgrade(r, w)
	if err != nil {
		return
	}
	defer conn.Close()
	done := make(chan struct{})
	defer close(done)
	replies := make(chan ws.Frame)
	go readControls(rw.Reader, replies, done)
	if initial != nil && writeEvent(conn, initial) != nil {
		return
	}
	for {
		select {
		case <-r.Context().Done():
			return
		case reply, ok := <-replies:
			if !ok || writeFrame(conn, reply) != nil || reply.Header.OpCode == ws.OpClose {
				return
			}
		case event, ok := <-events:
			if !ok || writeEvent(conn, sample(event)) != nil {
				return
			}
		}
	}
}
