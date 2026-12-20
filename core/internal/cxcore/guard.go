package cxcore

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"strings"

	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/listener"
)

const maxControllerBody = 16 << 20

type statusCapture struct {
	http.ResponseWriter
	status int
}

func (w *statusCapture) WriteHeader(code int) {
	if w.status == 0 {
		w.status = code
	}
	w.ResponseWriter.WriteHeader(code)
}

func (w *statusCapture) Write(p []byte) (int, error) {
	if w.status == 0 {
		w.status = http.StatusOK
	}
	return w.ResponseWriter.Write(p)
}

// Serializes ordinary controller mutations with Start/StopAll. Hijacked
// telemetry streams are read-only and deliberately excluded from the lock.
func withCoreRequestGuard(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
			next.ServeHTTP(w, r)
			return
		}
		coreMu.RLock()
		defer coreMu.RUnlock()
		if currentController == nil {
			writeJSONError(w, r, http.StatusServiceUnavailable, "内核正在停止或尚未启动")
			return
		}
		replacement, patch, status, err := preflightConfigMutation(r)
		if err != nil {
			writeJSONError(w, r, status, err.Error())
			return
		}
		if replacement == nil && !patch {
			next.ServeHTTP(w, r)
			return
		}
		captured := &statusCapture{ResponseWriter: w}
		next.ServeHTTP(captured, r)
		if captured.status >= 200 && captured.status < 300 {
			if replacement != nil {
				updateExitProxyFromExecutor(replacement.Users, true)
			} else {
				updateExitProxyFromExecutor(nil, false)
			}
		}
	})
}

// Mihomo's ReCreateMixed can leave a closed TCP listener behind after a UDP
// bind failure. Configuration hot reloads get the same UDP precheck as startup.
func preflightConfigMutation(r *http.Request) (*config.Config, bool, int, error) {
	if r.URL.Path != "/configs" || r.Body == nil {
		return nil, false, 0, nil
	}
	if r.Method != http.MethodPut && r.Method != http.MethodPatch {
		return nil, false, 0, nil
	}
	patch := r.Method == http.MethodPatch
	body, err := io.ReadAll(io.LimitReader(r.Body, maxControllerBody+1))
	_ = r.Body.Close()
	r.Body = io.NopCloser(bytes.NewReader(body))
	r.ContentLength = int64(len(body))
	if err != nil {
		return nil, patch, http.StatusBadRequest, err
	}
	if len(body) > maxControllerBody {
		return nil, patch, http.StatusRequestEntityTooLarge, errors.New("配置请求过大")
	}
	current := executor.GetGeneral()
	switch r.Method {
	case http.MethodPut:
		var req struct {
			Payload string `json:"payload"`
		}
		if err := json.Unmarshal(body, &req); err != nil {
			return nil, false, http.StatusBadRequest, errors.New("请求格式错误")
		}
		if req.Payload == "" {
			return nil, false, 0, nil
		}
		cfg, err := config.Parse([]byte(req.Payload))
		if err != nil {
			return nil, true, http.StatusBadRequest, err
		}
		if current != nil && cfg.General.MixedPort == current.MixedPort {
			return cfg, true, 0, nil
		}
		if err := checkMixedUDP(cfg.General); err != nil {
			return nil, true, http.StatusConflict, err
		}
		return cfg, true, 0, nil
	case http.MethodPatch:
		var req struct {
			MixedPort   *int    `json:"mixed-port"`
			AllowLan    *bool   `json:"allow-lan"`
			BindAddress *string `json:"bind-address"`
		}
		if err := json.Unmarshal(body, &req); err != nil {
			return nil, true, 0, nil
		}
		if req.MixedPort == nil {
			return nil, true, 0, nil
		}
		var expected config.General
		if current != nil {
			expected = *current
		}
		if req.AllowLan != nil {
			expected.AllowLan = *req.AllowLan
		}
		if req.BindAddress != nil {
			expected.BindAddress = *req.BindAddress
		} else {
			expected.BindAddress = listener.BindAddress()
		}
		expected.MixedPort = *req.MixedPort
		if current != nil && expected.MixedPort == current.MixedPort {
			return nil, true, 0, nil
		}
		if err := checkMixedUDP(&expected); err != nil {
			return nil, true, http.StatusConflict, err
		}
		return nil, true, 0, nil
	}
	return nil, patch, 0, nil
}
