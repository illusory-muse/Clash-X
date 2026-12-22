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

func writeNetworkEvent(conn net.Conn, event netrefresh.Event) error {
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
	conn, rw, err := wsUpgrade(r, w)
	if err != nil {
		return
	}
	defer conn.Close()
	done := make(chan struct{})
	defer close(done)
	replies := make(chan ws.Frame)
	go readControls(rw.Reader, replies, done)
	revision, events, cancel := ctrl.network.Subscribe()
	defer cancel()
	if err := writeNetworkEvent(conn, netrefresh.Event{Revision: revision}); err != nil {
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
		case event := <-events:
			if err := writeNetworkEvent(conn, event); err != nil {
				return
			}
		}
	}
}
