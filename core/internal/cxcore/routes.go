package cxcore

import (
	"encoding/json"
	"net"
	"os"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/chi"
	"github.com/metacubex/chi/render"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/hub/route"
	"github.com/metacubex/mihomo/tunnel"
)

var (
	registerOnce sync.Once
	shutdownOnce sync.Once
	shutdownCh   = make(chan struct{})
)

// RegisterRoutes adds Clash-X specific endpoints next to the standard Mihomo
// controller routes. They inherit the controller secret authentication.
func RegisterRoutes() {
	registerOnce.Do(func() {
		route.Register(func(r chi.Router) {
			r.Get("/cx/info", handleInfo)
			r.Post("/cx/shutdown", handleShutdown)
			r.Get("/cx/exit-ip", handleExitIP)
			r.Post("/cx/mode", handleMode)
			r.Get("/cx/network", handleNetworkEvents)
			r.Get("/cx/traffic", handleTrafficStream)
			r.Get("/cx/logs", handleLogStream)
		})
	})
}

// ShutdownChan is closed once the core has finished its graceful shutdown.
func ShutdownChan() <-chan struct{} {
	return shutdownCh
}

// Shutdown stops all listeners and closes ShutdownChan.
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

func handleInfo(w http.ResponseWriter, r *http.Request) {
	general := executor.GetGeneral()
	mode, mixedPort := "rule", 0
	if general != nil {
		mode, mixedPort = general.Mode.String(), general.MixedPort
	}
	render.JSON(w, r, infoResponse{
		App:       "clashx",
		Version:   constant.Version,
		OS:        runtime.GOOS,
		Arch:      runtime.GOARCH,
		PID:       os.Getpid(),
		MixedPort: mixedPort,
		Mode:      mode,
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
		out = []string{}
	}
	return out
}

func handleShutdown(w http.ResponseWriter, r *http.Request) {
	render.NoContent(w, r)
	go func() {
		time.Sleep(80 * time.Millisecond)
		Shutdown()
	}()
}

// handleMode switches the tunnel mode without going through PATCH /configs,
// which mihomo disables in its CMFA/embed build (used by the Android core).
func handleMode(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Mode string `json:"mode"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSONError(w, r, 400, "请求格式错误")
		return
	}
	mode, ok := tunnel.ModeMapping[strings.ToLower(strings.TrimSpace(req.Mode))]
	if !ok {
		writeJSONError(w, r, 400, "无效的模式")
		return
	}
	// Mobile hosts close connections only after their runtime file is published.
	if setTunnelMode(mode) && (currentController == nil || !currentController.mobile) {
		closeAllConnections()
	}
	// The controller guard holds coreMu until the command is published.
	if currentController != nil && !currentController.mobile {
		currentController.control.Supersede()
	}
	render.JSON(w, r, render.M{"mode": mode.String()})
}

func writeJSONError(w http.ResponseWriter, r *http.Request, status int, message string) {
	render.Status(r, status)
	render.JSON(w, r, render.M{"message": message})
}
