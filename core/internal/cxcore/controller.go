package cxcore

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/sirupsen/logrus"

	"clashx/core/internal/application"
	"clashx/core/internal/netrefresh"
)

type controller struct {
	server            *http.Server
	cancel            context.CancelFunc
	done              chan struct{}
	network           *netrefresh.Coordinator
	stopNetworkEvents func()
	web               *WebProfiles
	runtime           runtimeState
	control           application.Control
	probes            delayProbes
	probeJobs         probeJobManager
	providerRefresh   providerRefreshManager
	mobile            bool
	tunActive         bool
	home              string
}

var currentController *controller

// hostHome is the engine home directory for this process.
var hostHome string

// hostConfigPath is the startup config file, which provider caches must
// never overwrite.
var hostConfigPath string

// SetConfigPath records the startup config file path.
func SetConfigPath(path string) { hostConfigPath = path }

// Downloads canceled by StopAll can still be in flight until their request
// context unwinds. New engines must wait before touching resolver/dialer.
var retiredProviderRefreshes []<-chan struct{}

// Probes canceled by stop can still be in flight inside concord until
// their request unwinds; a new engine must wait for them.
var retiredProbes <-chan struct{}

func canStartLocked() error {
	if currentController != nil {
		return errors.New("内核已在运行")
	}
	if retiredProbes != nil {
		select {
		case <-retiredProbes:
			retiredProbes = nil
		default:
			return errDelayBusy
		}
	}
	if retiredProviderRefreshesPendingLocked() {
		return errRefreshBusy
	}
	return nil
}

func retiredProviderRefreshesPendingLocked() bool {
	if len(retiredProviderRefreshes) == 0 {
		return false
	}
	pending := false
	kept := retiredProviderRefreshes[:0]
	for _, ch := range retiredProviderRefreshes {
		select {
		case <-ch:
		default:
			pending = true
			kept = append(kept, ch)
		}
	}
	retiredProviderRefreshes = kept
	return pending
}

// Start starts a core without persisting configuration changes.
func Start(data []byte, addr, secret string) error {
	return startRuntime(data, addr, secret, nil)
}

func startRuntime(data []byte, addr, secret string, web *WebProfiles) error {
	if strings.TrimSpace(secret) == "" {
		return errors.New("控制 API 密钥不能为空")
	}
	coreMu.Lock()
	defer coreMu.Unlock()
	if err := canStartLocked(); err != nil {
		return err
	}
	if web != nil {
		if web.HasRuntime() {
			data = []byte(web.state.Runtime)
		}
		web.liveYAML = string(data)
	}
	cfg, err := parseRuntime(data, hostHome)
	if err != nil {
		return wrapConfigStartup(fmt.Errorf("无法加载运行配置：%w", err))
	}
	if web != nil {
		// allow-lan is forced off by Clash-X, including saved runtimes.
		cfg.AllowLan = false
		cfg.BindAddress = ""
		if web.HasRuntime() && web.state.ActiveID != "" &&
			!web.state.ActiveLocal() && !web.validSubscriptionRuntime(cfg) {
			return errInvalidProfiles
		}
	}
	return startCoreLocked(cfg, addr, secret, false, nil, web, nil)
}

// startCoreLocked starts the engine and the host controller. A nil engine
// selects the desktop subprocess; Android passes its embedded engine.
func startCoreLocked(cfg *RuntimeConfig, addr, secret string, mobile bool, networkHook func(), web *WebProfiles, eng Engine) error {
	if err := normalizeBind(cfg); err != nil {
		return err
	}
	if err := preflightListeners(nil, cfg); err != nil {
		return err
	}
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return fmt.Errorf("控制端口监听失败：%w", err)
	}
	// The internal controller address is probed free, then released for
	// concord to bind; another process can win that race. If the start
	// fails and the address turns out occupied, retry on a fresh one
	// (desktop/Web only: Android's embedded engine is passed in).
	attempts := 1
	if eng == nil {
		attempts = 3
	}
	var ctrl *controller
	var client *engineClient
	for attempt := 0; ; attempt++ {
		internalAddr, err := freeLoopbackAddr()
		if err != nil {
			_ = ln.Close()
			return err
		}
		internalSecret := rand.Text()
		client = newEngineClient(internalAddr, internalSecret)
		attemptEng := eng
		if attemptEng == nil {
			attemptEng = engineFactory(hostHome, internalAddr, internalSecret)
		} else if binder, ok := attemptEng.(interface{ bind(*engineClient) }); ok {
			binder.bind(client)
		}
		ctrl = &controller{
			web: web, mobile: mobile, home: hostHome,
			runtime: runtimeState{engine: attemptEng, client: client, active: cfg, web: web != nil},
			control: application.Control{SessionID: rand.Text()},
			done:    make(chan struct{}),
		}
		if setter, ok := attemptEng.(interface{ setExitHandler(func(error)) }); ok {
			owner := ctrl
			setter.setExitHandler(func(exitErr error) {
				// Concord died under a running host. Shut the host down
				// so the supervisor restarts the pair, as it did when the
				// embedded core's death took the host with it.
				logrus.Errorf("[ClashX] concord 内核意外退出，宿主随之关闭以便重启: %v", exitErr)
				go func() {
					coreMu.Lock()
					current := currentController == owner
					coreMu.Unlock()
					if current {
						Shutdown()
					}
				}()
			})
		}
		if err := attemptEng.Start(cfg); err != nil {
			// A part-started engine must not keep listeners bound: the
			// next start would misread its own ports as occupied.
			attemptEng.Stop()
			if attempt+1 < attempts && loopbackOccupied(internalAddr) {
				continue
			}
			_ = ln.Close()
			return wrapConfigStartup(err)
		}
		eng = attemptEng
		break
	}
	if err := ctrl.runtime.verify(cfg); err != nil {
		// A Web host with no TUN device must still expose the console for repair.
		if web == nil || cfg.Tun.Enable && checkListeners(cfg) == nil {
			if web != nil {
				logrus.Warn("TUN 未就绪，已保留 Web 控制台供修复；未将失败写入配置库")
			} else {
				eng.Stop()
				_ = ln.Close()
				return err
			}
		} else {
			eng.Stop()
			_ = ln.Close()
			return err
		}
	}
	recordExitProxy(cfg)
	ctx, cancel := context.WithCancel(context.Background())
	ctrl.cancel = cancel
	ctrl.server = &http.Server{
		Handler:           ctrl.guard(client.proxy, secret),
		ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 90 * time.Second,
		BaseContext: func(net.Listener) context.Context { return ctx },
	}
	ctrl.network = netrefresh.NewCoordinator(netrefresh.Options{
		OnRefresh: func(reason string) {
			ctrl.runtime.changes.Lock()
			defer ctrl.runtime.changes.Unlock()
			refreshNetworkState(ctrl, reason, networkHook)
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

func stopController() bool {
	if currentController == nil {
		return true
	}
	ctrl := currentController
	currentController = nil
	ctrl.probeJobs.cancelAll()
	if err := ctrl.probes.interrupt(); err != nil {
		retiredProbes = ctrl.probes.drained
		logrus.Warn("测速未在限定时间内退出，已阻止同进程内核重启直至测速结束")
	}
	if drained := ctrl.providerRefresh.cancelForStop(); drained != nil {
		retiredProviderRefreshes = append(retiredProviderRefreshes, drained)
		logrus.Warn("提供者刷新未在停止时退出，已阻止同进程内核重启直至下载结束")
	}
	if ctrl.stopNetworkEvents != nil {
		ctrl.stopNetworkEvents()
		ctrl.stopNetworkEvents = nil
	}
	ctrl.network.Close()
	ctrl.cancel()
	if err := ctrl.server.Close(); err != nil {
		logrus.Warnf("关闭控制服务失败: %v", err)
	}
	<-ctrl.done
	ctrl.probeJobs.clear()
	return ctrl.runtime.engine.Stop()
}

var coreMu sync.RWMutex

// StopAll tears down the controller and the engine.
func StopAll() {
	StopForRestart()
}

// StopForRestart tells embedded hosts whether this process can safely run a
// new engine.
func StopForRestart() bool {
	coreMu.Lock()
	defer coreMu.Unlock()
	reusable := stopController()
	recordExitProxy(nil)
	return reusable
}

// SetHome records the engine home directory (desktop/Web startup, Android
// JNI). Provider paths and the runtime file live under it.
func SetHome(home string) {
	hostHome = home
}

// Home returns the engine home directory.
func Home() string { return hostHome }

// interruptDownloads cancels probe jobs, in-flight delay probes, and
// provider refresh before a configuration mutation or stop.
func (c *controller) interruptDownloads() error {
	c.probeJobs.cancelAll()
	c.providerRefresh.interrupt()
	return c.probes.interrupt()
}
