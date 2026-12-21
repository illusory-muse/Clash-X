package cxcore

import (
	"bufio"
	"encoding/json"
	"io"
	"net"
	_ "unsafe"

	"github.com/metacubex/http"

	"clashx/core/internal/netrefresh"
)

//go:linkname wsUpgrade github.com/metacubex/mihomo/hub/route.wsUpgrade
func wsUpgrade(r *http.Request, w http.ResponseWriter) (conn net.Conn, rw *bufio.ReadWriter, err error)

//go:linkname wsWriteServerText github.com/metacubex/mihomo/hub/route.wsWriteServerText
func wsWriteServerText(w io.Writer, p []byte) error

func writeNetworkEvent(conn net.Conn, event netrefresh.Event) error {
	payload, err := json.Marshal(event)
	if err != nil {
		return err
	}
	return wsWriteServerText(conn, payload)
}

// handleNetworkEvents pushes core-confirmed network refreshes to Flutter over
// the authenticated controller WebSocket. Origin/CSRF enforcement lives in webhost.
func handleNetworkEvents(w http.ResponseWriter, r *http.Request) {
	coreMu.RLock()
	ctrl := currentController
	coreMu.RUnlock()
	if ctrl == nil {
		writeJSONError(w, r, http.StatusServiceUnavailable, "内核正在停止或尚未启动")
		return
	}
	conn, rw, err := wsUpgrade(r, w)
	if err != nil {
		return
	}
	defer conn.Close()
	disconnected := make(chan struct{})
	go func() {
		defer close(disconnected)
		var frame [1]byte
		for {
			if _, err := rw.Reader.Read(frame[:]); err != nil || frame[0]&0x0f == 0x8 {
				return
			}
		}
	}()
	revision, events, cancel := ctrl.network.Subscribe()
	defer cancel()
	if err := writeNetworkEvent(conn, netrefresh.Event{Revision: revision}); err != nil {
		return
	}
	for {
		select {
		case <-disconnected:
			return
		case event := <-events:
			if err := writeNetworkEvent(conn, event); err != nil {
				return
			}
		}
	}
}
