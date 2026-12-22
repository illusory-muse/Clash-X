package cxcore

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"net"
	"strings"
	"time"
	_ "unsafe" // go:linkname

	"github.com/metacubex/chi"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/hub/route"
	"github.com/metacubex/mihomo/listener"
	"github.com/sirupsen/logrus"

	"clashx/core/internal/netrefresh"
)

// Mihomo v1.19.35 exports only asynchronous ReCreateServer. Reuse its
// authenticated REST/WS handler, but own the lifetime of the loopback listener.
// Keep this signature in sync with hub/route/server.go on dependency upgrades.
//
//go:linkname controllerRouter github.com/metacubex/mihomo/hub/route.router
func controllerRouter(debug bool, secret, dohServer string, cors route.Cors) *chi.Mux

type controller struct {
	server            *http.Server
	cancel            context.CancelFunc
	done              chan struct{}
	network           *netrefresh.Coordinator
	stopNetworkEvents func()
	web               *WebProfiles
	runtime           runtimeState
	mobile            bool
}

// Server.Close excludes hijacked connections. Only take ownership after a
// successful upgrade; ordinary HTTP errors still need to reach the client.
type streamWriter struct {
	http.ResponseWriter
	ctx     context.Context
	release func()
}

func (w *streamWriter) Hijack() (net.Conn, *bufio.ReadWriter, error) {
	conn, rw, err := http.NewResponseController(w.ResponseWriter).Hijack()
	if err == nil {
		stop := context.AfterFunc(w.ctx, func() { _ = conn.Close() })
		w.release = func() {
			if stop() {
				_ = conn.Close()
			}
		}
	}
	return conn, rw, err
}

func withStreamLifetime(ctx context.Context, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
			next.ServeHTTP(w, r)
			return
		}
		s := &streamWriter{ResponseWriter: w, ctx: ctx}
		defer func() {
			if s.release != nil {
				s.release()
			}
		}()
		next.ServeHTTP(s, r)
	})
}

var currentController *controller

// Start starts a core without persisting configuration changes.
func Start(data []byte, addr, secret string) error {
	return StartWithConfigStore(data, addr, secret, "")
}

// StartWithConfigStore saves accepted runtime payloads to a host-selected file.
func StartWithConfigStore(data []byte, addr, secret, activePath string) error {
	return startWithStore(data, addr, secret, activePath, nil)
}

func startWithStore(data []byte, addr, secret, activePath string, web *WebProfiles) error {
	if strings.TrimSpace(secret) == "" {
		return errors.New("控制 API 密钥不能为空")
	}
	if web != nil {
		if web.HasRuntime() {
			data = []byte(web.state.Runtime)
		}
		web.liveYAML = string(data)
	}
	cfg, err := parseRuntime(data)
	if err != nil {
		return fmt.Errorf("无法加载内核运行配置: %w", err)
	}
	cfg.Controller.ExternalController = addr
	cfg.Controller.Secret = secret
	return startCore(cfg, false, nil, activePath, web)
}

func startCore(cfg *config.Config, mobile bool, networkHook func(), activePath string, web *WebProfiles) error {
	coreMu.Lock()
	defer coreMu.Unlock()
	if currentController != nil {
		return errors.New("内核已在运行")
	}
	if err := normalizeBind(cfg.General); err != nil {
		return err
	}
	if err := preflightListeners(nil, cfg); err != nil {
		return err
	}
	c := cfg.Controller
	ln, err := net.Listen("tcp", c.ExternalController)
	if err != nil {
		return fmt.Errorf("控制端口监听失败: %w", err)
	}
	ctrl := &controller{
		web: web, mobile: mobile, runtime: runtimeState{active: cfg},
		done: make(chan struct{}),
	}
	err = ctrl.runtime.applyConfig(cfg)
	// A Web host with no TUN device must still expose the console for repair.
	if err == nil {
		err = checkListeners(cfg, web == nil)
	}
	if err != nil {
		_ = ln.Close()
		ctrl.runtime.stopDNS()
		stopListeners()
		return err
	}
	if web != nil && cfg.General.Tun.Enable && !listener.GetTunConf().Enable {
		logrus.Warn("TUN 未就绪，已保留 Web 控制台供修复；未将失败写入配置库")
	}
	recordExitProxy(cfg.General, cfg.Users)
	RegisterRoutes()
	router := controllerRouter(false, c.Secret, "", route.Cors{
		AllowOrigins: c.Cors.AllowOrigins, AllowPrivateNetwork: c.Cors.AllowPrivateNetwork,
	})
	ctx, cancel := context.WithCancel(context.Background())
	ctrl.cancel = cancel
	ctrl.server = &http.Server{
		Handler:           withStreamLifetime(ctx, ctrl.guard(router, c.Secret, activePath)),
		ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 30 * time.Second, IdleTimeout: 90 * time.Second,
		BaseContext: func(net.Listener) context.Context { return ctx },
	}
	ctrl.network = netrefresh.NewCoordinator(netrefresh.Options{
		OnRefresh: func(reason string) {
			ctrl.runtime.changes.Lock()
			defer ctrl.runtime.changes.Unlock()
			refreshNetworkState(reason, networkHook)
		},
	})
	if !mobile {
		stopEvents, err := startPlatformNetworkEvents(func(reason string) {
			ctrl.network.Trigger(reason)
		})
		if err != nil {
			logrus.Warnf("[ClashX] network change monitor unavailable: %v", err)
		} else {
			ctrl.stopNetworkEvents = stopEvents
		}
	}
	currentController = ctrl
	go func() {
		defer close(ctrl.done)
		if err := ctrl.server.Serve(ln); !errors.Is(err, http.ErrServerClosed) {
			logrus.Errorf("控制服务异常退出: %v", err)
		}
	}()
	return nil
}

func stopController() {
	if currentController == nil {
		return
	}
	if currentController.stopNetworkEvents != nil {
		currentController.stopNetworkEvents()
		currentController.stopNetworkEvents = nil
	}
	currentController.network.Close()
	currentController.cancel()
	if err := currentController.server.Close(); err != nil {
		logrus.Warnf("关闭控制服务失败: %v", err)
	}
	// Serve can start after Close; wait for it to release its listener too.
	<-currentController.done
	currentController.runtime.stopDNS()
	currentController = nil
}
