package cxcore

import (
	"bufio"
	"net"
	"net/http"
	"os"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/gobwas/ws"

	"clashx/core/internal/netrefresh"
	"clashx/core/internal/telemetry"
)

var (
	shutdownOnce sync.Once
	shutdownCh   = make(chan struct{})
)

// ShutdownChan is closed once the core has finished its graceful shutdown.
func ShutdownChan() <-chan struct{} {
	return shutdownCh
}

// Shutdown stops the controller and engine and closes ShutdownChan.
func Shutdown() {
	shutdownOnce.Do(func() {
		StopAll()
		close(shutdownCh)
	})
}

type infoResponse struct {
	App       string   `json:"app"`
	Version   string   `json:"version"`
	OS        string   `json:"os"`
	Arch      string   `json:"arch"`
	PID       int      `json:"pid"`
	MixedPort int      `json:"mixedPort"`
	Mode      string   `json:"mode"`
	LANIPs    []string `json:"lanIps"`
}

func (c *controller) handleInfo(w http.ResponseWriter, r *http.Request) {
	general := c.runtime.active
	writeJSON(w, infoResponse{
		App:       "clashx",
		Version:   ConcordVersion,
		OS:        runtime.GOOS,
		Arch:      runtime.GOARCH,
		PID:       os.Getpid(),
		MixedPort: general.MixedPort,
		Mode:      general.Mode,
		LANIPs:    LANIPs(),
	})
}

// LANIPs returns the machine's non-loopback IPv4 addresses (private first).
func LANIPs() []string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return []string{}
	}
	var public []string
	var private []string
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, addr := range addrs {
			var ip net.IP
			switch v := addr.(type) {
			case *net.IPNet:
				ip = v.IP
			case *net.IPAddr:
				ip = v.IP
			}
			ip4 := ip.To4()
			if ip4 == nil || ip4.IsLoopback() || ip4.IsLinkLocalUnicast() {
				continue
			}
			if ip4.IsPrivate() {
				private = append(private, ip4.String())
			} else {
				public = append(public, ip4.String())
			}
		}
	}
	out := append(private, public...)
	if out == nil {
		return []string{}
	}
	return out
}

func (c *controller) handleShutdown(w http.ResponseWriter, r *http.Request) {
	w.WriteHeader(http.StatusNoContent)
	go func() {
		time.Sleep(80 * time.Millisecond)
		Shutdown()
	}()
}

func (c *controller) handleMode(w http.ResponseWriter, r *http.Request, body []byte) {
	var req struct {
		Mode string `json:"mode"`
	}
	if decodeObject(body, &req) != nil || !validMode(req.Mode) {
		writeJSONError(w, r, http.StatusBadRequest, "无效的模式")
		return
	}
	mode := strings.ToLower(req.Mode)
	beforeMode := c.runtime.active.Mode
	if err := c.legacyChange(c.runtime.patch(RuntimePatch{Mode: &mode}, nil)); err != nil {
		writeMutationError(w, r, err)
		return
	}
	// Mobile hosts close connections only after their runtime file is published.
	if beforeMode != mode && !c.mobile {
		c.closeAllConnections()
	}
	writeJSON(w, map[string]string{"mode": mode})
}

func (c *controller) handleNetworkEvents(w http.ResponseWriter, r *http.Request) {
	revision, events, cancel := c.network.Subscribe()
	defer cancel()
	conn, rw, err := wsUpgrade(r, w)
	if err != nil {
		return
	}
	telemetry.Serve(r.Context(), conn, rw.Reader, events, netrefresh.Event{Revision: revision},
		func(event netrefresh.Event) any { return event })
}

// wsUpgrade hijacks the connection after the WebSocket handshake.
func wsUpgrade(r *http.Request, w http.ResponseWriter) (net.Conn, *bufio.ReadWriter, error) {
	if !strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
		writeJSONError(w, r, http.StatusBadRequest, "需要 WebSocket 升级")
		return nil, nil, http.ErrNotSupported
	}
	conn, rw, _, err := ws.UpgradeHTTP(r, w)
	if err != nil {
		return nil, nil, err
	}
	return conn, rw, nil
}
