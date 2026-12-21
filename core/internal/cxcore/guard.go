package cxcore

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"strings"
	"sync"

	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/adapter/inbound"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/listener"
	"github.com/metacubex/mihomo/tunnel"
)

const maxControllerBody = 16 << 20

type statusCapture struct {
	http.ResponseWriter
	status int
	body   bytes.Buffer
}

func (w *statusCapture) WriteHeader(code int) {
	if w.status == 0 {
		w.status = code
	}
}

func (w *statusCapture) Write(p []byte) (int, error) {
	if w.status == 0 {
		w.status = http.StatusOK
	}
	return w.body.Write(p)
}

func (w *statusCapture) commit() {
	if w.status == 0 {
		w.status = http.StatusOK
	}
	w.ResponseWriter.WriteHeader(w.status)
	if w.body.Len() > 0 {
		_, _ = w.ResponseWriter.Write(w.body.Bytes())
	}
}

// Read-only telemetry streams can last indefinitely. They must not hold the
// lifecycle read lock, or shutdown/restart waits on the stream that only the
// controller teardown would end. Mutating requests never take this path.
func isReadOnlyStream(r *http.Request) bool {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		return false
	}
	switch path.Clean("/" + r.URL.Path) {
	case "/traffic", "/logs", "/memory", "/cx/network":
		return true
	case "/connections":
		return strings.EqualFold(r.Header.Get("Upgrade"), "websocket")
	default:
		return false
	}
}

type configMutationPlan struct {
	payload     string
	replacement *config.Config
	target      *config.General
}

// Serializes ordinary controller mutations with Start/StopAll.
func withCoreRequestGuard(next http.Handler, activePath string) http.Handler {
	var mutations sync.Mutex
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if isReadOnlyStream(r) {
			next.ServeHTTP(w, r)
			return
		}
		coreMu.RLock()
		defer coreMu.RUnlock()
		if currentController == nil {
			writeJSONError(w, r, http.StatusServiceUnavailable, "内核正在停止或尚未启动")
			return
		}
		web := currentController.web
		if !isConfigMutation(r) && !(web != nil && r.Method == http.MethodPost && path.Clean("/"+r.URL.Path) == "/cx/mode") {
			next.ServeHTTP(w, r)
			return
		}
		// Web profile commits share this lock with legacy configuration writes.
		mu := &mutations
		if web != nil {
			mu = &web.mu
		}
		mu.Lock()
		defer mu.Unlock()
		if web != nil && r.Method == http.MethodPut && web.state.Revision != "0" {
			writeJSONError(w, r, http.StatusConflict, "服务器已启用配置库，请通过配置库切换配置")
			return
		}
		if r.Method == http.MethodPost || r.Body == nil {
			next.ServeHTTP(w, r)
			return
		}
		current := executor.GetGeneral()
		plan, status, err := preflightConfigMutation(r, current)
		if err != nil {
			writeJSONError(w, r, status, err.Error())
			return
		}
		captured := &statusCapture{ResponseWriter: w}
		next.ServeHTTP(captured, r)
		if captured.status < 200 || captured.status >= 300 {
			captured.commit()
			return
		}
		if plan.target != nil && plan.target.MixedPort != 0 {
			if err := mixedListenerReady(plan.target); err != nil {
				restoreMixedListener(current)
				updateExitProxyFromExecutor(nil, false)
				writeJSONError(w, r, http.StatusConflict, "配置已恢复，混合代理端口未就绪："+err.Error())
				return
			}
		}
		if plan.replacement != nil {
			if web != nil {
				web.running = plan.replacement
			}
			updateExitProxyFromExecutor(plan.replacement.Users, true)
		} else {
			updateExitProxyFromExecutor(nil, false)
		}
		if activePath != "" && plan.payload != "" {
			if err := saveActiveConfig(activePath, plan.payload); err != nil {
				writeJSONError(w, r, http.StatusInternalServerError, "配置已应用但无法保存，重启后将恢复上次配置，请检查数据目录权限和空间")
				return
			}
		}
		captured.commit()
	})
}

func saveActiveConfig(filename, payload string) error {
	root, err := openExistingRoot(filepath.Dir(filename))
	if err != nil {
		return err
	}
	defer root.Close()
	return writeRootFileAtomic(root, filepath.Base(filename), strings.NewReader(payload), 0o600)
}

func restoreMixedListener(previous *config.General) {
	if previous == nil {
		return
	}
	listener.SetAllowLan(previous.AllowLan)
	listener.SetBindAddress(previous.BindAddress)
	listener.ReCreateMixed(previous.MixedPort, tunnel.Tunnel)
}

func checkMixedAvailable(g *config.General) error {
	if g.MixedPort == 0 {
		return nil
	}
	if err := checkMixedUDP(g); err != nil {
		return err
	}
	probe, err := inbound.NewListenConfig().Listen(context.Background(), "tcp", mixedAddress(g))
	if err != nil {
		return fmt.Errorf("混合代理 TCP 端口 %d 无法监听：%w", g.MixedPort, err)
	}
	return probe.Close()
}

func mixedListenerChanged(current, next *config.General) bool {
	if next == nil || next.MixedPort == 0 {
		return false
	}
	if current == nil || current.MixedPort == 0 {
		return true
	}
	return current.MixedPort != next.MixedPort || mixedAddress(current) != mixedAddress(next)
}

func preflightReplacement(current, target *config.General) error {
	if target.MixedPort != 0 && (current == nil || target.MixedPort != current.MixedPort) {
		return checkMixedAvailable(target)
	}
	return nil
}

func parsePathConfig(rawPath string) (*config.Config, bool) {
	path := rawPath
	if path == "" {
		path = C.Path.Config()
	} else if !filepath.IsAbs(path) || !C.Path.IsSafePath(path) {
		// Let the controller handler produce its normal validation error.
		return nil, false
	}
	data, err := os.ReadFile(path)
	if err != nil || len(data) == 0 {
		return nil, false
	}
	cfg, err := config.Parse(data)
	if err != nil {
		return nil, false
	}
	return cfg, true
}

func isConfigMutation(r *http.Request) bool {
	return (r.Method == http.MethodPut || r.Method == http.MethodPatch) && path.Clean("/"+r.URL.Path) == "/configs"
}

// Mihomo's ReCreateMixed can leave a closed TCP listener behind after a bind
// failure. Hot reloads get the same TCP/UDP precheck as startup whenever the
// listener moves to a different port. Same-port bind changes are verified
// after apply and rolled back if the new address cannot listen.
func preflightConfigMutation(r *http.Request, current *config.General) (configMutationPlan, int, error) {
	body, err := io.ReadAll(io.LimitReader(r.Body, maxControllerBody+1))
	_ = r.Body.Close()
	r.Body = io.NopCloser(bytes.NewReader(body))
	r.ContentLength = int64(len(body))
	if err != nil {
		return configMutationPlan{}, http.StatusBadRequest, err
	}
	if len(body) > maxControllerBody {
		return configMutationPlan{}, http.StatusRequestEntityTooLarge, errors.New("配置请求过大")
	}
	switch r.Method {
	case http.MethodPut:
		var req struct {
			Path    string `json:"path"`
			Payload string `json:"payload"`
		}
		if err := json.Unmarshal(body, &req); err != nil {
			return configMutationPlan{}, http.StatusBadRequest, errors.New("请求格式错误")
		}
		var cfg *config.Config
		if req.Payload != "" {
			cfg, err = config.Parse([]byte(req.Payload))
			if err != nil {
				return configMutationPlan{}, http.StatusBadRequest, err
			}
		} else {
			cfg, _ = parsePathConfig(req.Path)
		}
		if cfg == nil {
			return configMutationPlan{}, 0, nil
		}
		plan := configMutationPlan{payload: req.Payload, replacement: cfg, target: cfg.General}
		if err := preflightReplacement(current, cfg.General); err != nil {
			return plan, http.StatusConflict, err
		}
		return plan, 0, nil
	case http.MethodPatch:
		var req struct {
			MixedPort   *int    `json:"mixed-port"`
			AllowLan    *bool   `json:"allow-lan"`
			BindAddress *string `json:"bind-address"`
		}
		if err := json.Unmarshal(body, &req); err != nil {
			return configMutationPlan{}, 0, nil
		}
		var expected config.General
		if current != nil {
			expected = *current
		}
		if req.MixedPort != nil {
			expected.MixedPort = *req.MixedPort
		}
		if req.AllowLan != nil {
			expected.AllowLan = *req.AllowLan
		}
		if req.BindAddress != nil {
			expected.BindAddress = *req.BindAddress
		}
		plan := configMutationPlan{target: &expected}
		if mixedListenerChanged(current, &expected) && (current == nil || expected.MixedPort != current.MixedPort) {
			if err := checkMixedAvailable(&expected); err != nil {
				return plan, http.StatusConflict, err
			}
		}
		return plan, 0, nil
	}
	return configMutationPlan{}, 0, nil
}
