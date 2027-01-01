package cxcore

import (
	"bytes"
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"path"
	"path/filepath"
	"strings"
	"time"
	"unicode/utf8"

	"clashx/core/internal/storage"
)

const maxControllerBody = 16 << 20

func isReadOnlyStream(r *http.Request) bool {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		return false
	}
	switch path.Clean("/" + r.URL.Path) {
	case "/traffic", "/logs", "/memory", "/cx/network", "/cx/traffic", "/cx/logs":
		return true
	case "/connections":
		return strings.EqualFold(r.Header.Get("Upgrade"), "websocket")
	}
	return false
}

// No body read, path lookup or lock may precede authentication.
func authorized(r *http.Request, secret string) bool {
	token, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	if r.Method == http.MethodGet && strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
		if v := r.URL.Query().Get("token"); v != "" {
			token, ok = v, true
		}
	}
	return ok && secret != "" && subtle.ConstantTimeCompare([]byte(token), []byte(secret)) == 1
}

// guard is the host protocol layer in front of concord's controller. It
// owns /cx/* and the transactional writes; everything else is concord's
// standard REST/WS surface, proxied with the internal secret.
func (c *controller) guard(next http.Handler, secret string) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !authorized(r, secret) {
			writeJSONError(w, r, http.StatusUnauthorized, "未授权")
			return
		}
		endpoint := path.Clean("/" + r.URL.Path)
		if endpoint == "/cx/shutdown" && (c.web != nil || c.mobile) {
			writeJSONError(w, r, http.StatusForbidden, "内核由宿主服务管理")
			return
		}
		if endpoint == "/restart" || endpoint == "/upgrade" || strings.HasPrefix(endpoint, "/upgrade/") || strings.HasPrefix(endpoint, "/restart/") || endpoint == "/configs/geo" {
			writeJSONError(w, r, http.StatusForbidden, "内核由应用管理")
			return
		}
		if isReadOnlyStream(r) || (r.Method == http.MethodGet && endpoint == "/cx/exit-ip") {
			c.serveStreamOrExit(w, r, next, endpoint)
			return
		}
		if r.Method == http.MethodGet {
			if target, ok := matchDelayTarget(r.URL.EscapedPath()); ok {
				c.probeDelay(w, r, next, target)
				return
			}
		}
		if endpoint == "/cx/v1/probes" {
			c.startProbe(w, r)
			return
		}
		if id, ok := strings.CutPrefix(endpoint, "/cx/v1/probes/"); ok {
			if id == "" || strings.Contains(id, "/") {
				writeJSONError(w, r, http.StatusNotFound, "测速任务不存在")
				return
			}
			c.handleProbe(w, r, id)
			return
		}
		if endpoint == "/cx/v1/providers/refresh" {
			if r.Method != http.MethodPost {
				w.Header().Set("Allow", http.MethodPost)
				writeJSONError(w, r, http.StatusMethodNotAllowed, "仅支持 POST 请求")
				return
			}
			if r.Body != nil {
				if _, err := io.Copy(io.Discard, http.MaxBytesReader(w, r.Body, 64<<10)); err != nil {
					var tooLarge *http.MaxBytesError
					if errors.As(err, &tooLarge) {
						writeJSONError(w, r, http.StatusRequestEntityTooLarge, "配置请求过大")
					} else {
						writeJSONError(w, r, http.StatusBadRequest, "无法读取请求")
					}
					return
				}
			}
			c.refreshProviders(w, r)
			return
		}
		change := r.Method == http.MethodPatch || r.Method == http.MethodPut || r.Method == http.MethodPost
		var body []byte
		if change {
			limit := int64(64 << 10)
			if (endpoint == "/configs" || endpoint == "/cx/v1/runtime") && r.Method == http.MethodPut {
				limit = maxControllerBody
			}
			var err error
			body, err = io.ReadAll(http.MaxBytesReader(w, r.Body, limit))
			if err != nil {
				var tooLarge *http.MaxBytesError
				if errors.As(err, &tooLarge) {
					writeJSONError(w, r, http.StatusRequestEntityTooLarge, "配置请求过大")
				} else {
					writeJSONError(w, r, http.StatusBadRequest, "无法读取请求")
				}
				return
			}
			r.Body = io.NopCloser(bytes.NewReader(body))
		}
		mutate := change && (endpoint == "/configs" || endpoint == "/cx/mode" || endpoint == "/cx/v1/runtime")
		selecting := (r.Method == http.MethodPut || r.Method == http.MethodDelete) && strings.HasPrefix(r.URL.EscapedPath(), "/proxies/")
		locked := true
		if mutate {
			coreMu.Lock()
			defer func() {
				if locked {
					coreMu.Unlock()
				}
			}()
		} else {
			coreMu.RLock()
			defer func() {
				if locked {
					coreMu.RUnlock()
				}
			}()
		}
		if currentController != c || r.Context().Err() != nil {
			writeJSONError(w, r, http.StatusServiceUnavailable, "内核已停止或会话已更换")
			return
		}
		switch {
		case endpoint == "/cx/v1/snapshot" && r.Method == http.MethodGet:
			c.snapshot(w, r)
			return
		case endpoint == "/cx/info" && r.Method == http.MethodGet:
			c.handleInfo(w, r)
			return
		case endpoint == "/cx/shutdown" && r.Method == http.MethodPost:
			c.handleShutdown(w, r)
			return
		}
		if c.runtime.uncertain && (mutate || selecting) {
			writeMutationError(w, r, errRestoreRuntime)
			return
		}
		if selecting && c.web != nil && r.Header.Get("If-Match") != `"`+c.web.revision()+`"` {
			writeMutationError(w, r, errRevision)
			return
		}
		if selecting && r.Method == http.MethodPut {
			kind, found := c.runtime.client.proxyType(r.Context(), selectionName(r))
			if !found {
				writeJSONError(w, r, http.StatusNotFound, "代理组不存在")
				return
			}
			if kind != "Selector" {
				writeJSONError(w, r, http.StatusForbidden, "仅手动选择组支持切换节点")
				return
			}
		}
		if !mutate {
			if selecting && r.Method == http.MethodPut {
				// Switching a group closes its stale connections
				// (upstream v0.8.7); concord has no selector hook, so
				// the host closes them after a successful selection.
				// Same unlock as a plain read below: the checks are done
				// and the 204 must not queue configuration changes behind
				// a slow client. closeGroupConnections tolerates the core
				// stopping meanwhile (its errors are best-effort).
				locked = false
				coreMu.RUnlock()
				recorder := &statusRecorder{ResponseWriter: w}
				next.ServeHTTP(recorder, r)
				if recorder.status >= 200 && recorder.status < 300 {
					c.closeGroupConnections(selectionName(r))
				}
				return
			}
			// A plain proxied read (GET /proxies, /connections, ...) must
			// not hold coreMu for the whole response: a slow client would
			// otherwise block every configuration change behind it. The
			// controller identity was checked above; if the core stops
			// mid-response the proxy error handler answers 502/504.
			// (No server ReadTimeout, matching upstream's controller:
			// headers are bounded by ReadHeaderTimeout and bodies by
			// MaxBytesReader before the lock, while a whole-request read
			// deadline would cut slow uploads of a large runtime PUT.
			// The /traffic and /logs streams are hijacked websockets and
			// would not be bounded by it either way.)
			locked = false
			coreMu.RUnlock()
			next.ServeHTTP(w, r)
			return
		}
		if endpoint == "/cx/v1/runtime" {
			if r.Method != http.MethodPut {
				writeJSONError(w, r, http.StatusMethodNotAllowed, "仅支持 PUT")
				return
			}
			c.command(w, r, body)
			return
		}
		if endpoint == "/cx/mode" {
			if c.web != nil {
				writeJSONError(w, r, http.StatusForbidden, "请通过配置接口修改模式")
				return
			}
			c.handleMode(w, r, body)
			return
		}
		if c.mobile {
			writeJSONError(w, r, http.StatusForbidden, "Android 配置由 VPN 服务管理")
			return
		}
		switch r.Method {
		case http.MethodPut:
			if c.web != nil {
				writeJSONError(w, r, http.StatusConflict, "请通过服务器配置库切换配置")
				return
			}
			var req struct {
				Path    string `json:"path"`
				Payload string `json:"payload"`
			}
			if decodeObject(body, &req) != nil || req.Path != "" && req.Payload != "" {
				writeJSONError(w, r, 400, "配置请求格式错误")
				return
			}
			raw := []byte(req.Payload)
			if req.Payload == "" {
				data, err := readConfigPath(req.Path, maxControllerBody)
				if err != nil {
					writeJSONError(w, r, 400, "无法读取指定配置")
					return
				}
				raw = data
			}
			if err := c.interruptDownloads(); err != nil {
				writeMutationError(w, r, err)
				return
			}
			cfg, err := parseRuntime(raw, c.home)
			if err != nil {
				writeJSONError(w, r, 400, "配置无效，未应用")
				return
			}
			if err = c.legacyChange(c.runtime.replace(cfg, r.Context().Err)); err != nil {
				writeMutationError(w, r, err)
				return
			}
			c.closeAllConnections()
		case http.MethodPatch:
			var patch RuntimePatch
			if decodeObject(body, &patch) != nil || !patch.valid() {
				writeJSONError(w, r, 400, "不支持的配置变更")
				return
			}
			if c.web != nil {
				revision, err := c.web.patch(patch, r.Header.Get("If-Match"))
				if err != nil {
					writeMutationError(w, r, err)
					return
				}
				w.Header().Set("ETag", `"`+revision+`"`)
			} else {
				beforeMode := c.runtime.active.Mode
				if err := c.legacyChange(c.runtime.patch(patch, r.Context().Err)); err != nil {
					writeMutationError(w, r, err)
					return
				}
				if patch.Mode != nil && beforeMode != *patch.Mode {
					c.closeAllConnections()
				}
			}
		default:
			writeJSONError(w, r, http.StatusMethodNotAllowed, "不支持的请求方法")
			return
		}
		w.WriteHeader(http.StatusNoContent)
	})
}

func (c *controller) serveStreamOrExit(w http.ResponseWriter, r *http.Request, next http.Handler, endpoint string) {
	switch endpoint {
	case "/cx/network":
		c.handleNetworkEvents(w, r)
	case "/cx/exit-ip":
		handleExitIP(w, r)
	case "/cx/traffic":
		r.URL.Path = "/traffic"
		next.ServeHTTP(w, r)
	case "/cx/logs":
		r.URL.Path = "/logs"
		q := r.URL.Query()
		if q.Get("level") == "" {
			q.Set("level", "info")
			r.URL.RawQuery = q.Encode()
		}
		next.ServeHTTP(w, r)
	default:
		next.ServeHTTP(w, r)
	}
}

// probeDelay admits a bounded number of latency probes against the current
// configuration and proxies them to concord; a configuration change cancels
// them first so no result can describe the replaced profile.
func (c *controller) probeDelay(w http.ResponseWriter, r *http.Request, next http.Handler, target delayTarget) {
	if target.bulk {
		writeJSONError(w, r, http.StatusForbidden, "不支持整组测速，请按节点测速")
		return
	}
	coreMu.RLock()
	if currentController != c || r.Context().Err() != nil {
		coreMu.RUnlock()
		writeJSONError(w, r, http.StatusServiceUnavailable, "内核已停止或会话已更换")
		return
	}
	if target.provider == "" {
		kind, found := c.runtime.client.proxyType(r.Context(), target.name)
		if !found {
			coreMu.RUnlock()
			writeJSONError(w, r, http.StatusNotFound, "Resource not found")
			return
		}
		if groupTypes[kind] {
			coreMu.RUnlock()
			writeJSONError(w, r, http.StatusForbidden, "请直接对组内节点测速")
			return
		}
	}
	ctx, cancel := context.WithCancel(r.Context())
	done := c.probes.begin(cancel)
	coreMu.RUnlock()
	if done == nil {
		cancel()
		writeJSONError(w, r, http.StatusTooManyRequests, "并发测速请求过多")
		return
	}
	defer func() {
		done()
		cancel()
	}()
	// Concord enforces the probe timeout itself; bound the whole exchange
	// so a stuck probe cannot hold its slot past the client's patience.
	if ms := r.URL.Query().Get("timeout"); ms != "" {
		if value, err := time.ParseDuration(ms + "ms"); err == nil && value > 0 {
			var timeoutCancel context.CancelFunc
			ctx, timeoutCancel = context.WithTimeout(ctx, value+5*time.Second)
			defer timeoutCancel()
		}
	}
	next.ServeHTTP(w, r.WithContext(ctx))
}

// Match the controller's escaped route. A group name may contain an escaped
// slash, including at its end.
func selectionName(r *http.Request) string {
	route := r.URL.RawPath
	if route == "" {
		route = r.URL.Path
	}
	name := strings.TrimSuffix(strings.TrimPrefix(route, "/proxies/"), "/")
	if decoded, err := url.PathUnescape(name); err == nil {
		return decoded
	}
	return name
}

// Rejected requests leave the last command authoritative. A failed rollback
// cannot make that promise, even when the legacy request returned an error.
func (c *controller) legacyChange(err error) error {
	if (err == nil || errors.Is(err, errRestoreRuntime)) && !c.mobile {
		c.control.Supersede()
	}
	return err
}

func writeMutationError(w http.ResponseWriter, r *http.Request, err error) {
	switch {
	case errors.Is(err, errRestoreRuntime):
		writeJSONError(w, r, 500, errRestoreRuntime.Error())
	case errors.Is(err, errPublish):
		writeJSONError(w, r, 500, "无法保存配置，已恢复上次配置")
	case errors.Is(err, errRevision), errors.Is(err, errDelayBusy), errors.Is(err, errRefreshBusy):
		writeJSONError(w, r, 409, err.Error())
	case errors.Is(err, errListener):
		writeJSONError(w, r, 409, "配置已恢复，"+err.Error())
	default:
		writeJSONError(w, r, 400, "不支持的配置变更")
	}
}

func readConfigPath(name string, limit int64) ([]byte, error) {
	if name == "" {
		name = filepath.Join(hostHome, "config.yaml")
	}
	if !filepath.IsAbs(name) {
		return nil, errInvalidProfiles
	}
	root, err := storage.OpenExistingRoot(hostHome)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	rel, err := filepath.Rel(hostHome, name)
	if err != nil || !filepath.IsLocal(rel) {
		return nil, errInvalidProfiles
	}
	info, err := root.Lstat(rel)
	if err != nil {
		return nil, err
	}
	return storage.ReadRegular(root, rel, info, limit, false)
}

func asText(v any) string { s, _ := v.(string); return s }

func decodeObject(body []byte, dest any) error {
	data := bytes.TrimSpace(body)
	if len(data) == 0 || data[0] != '{' || !utf8.Valid(data) {
		return errInvalidProfiles
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	if err := dec.Decode(dest); err != nil {
		return err
	}
	if dec.Decode(new(any)) != io.EOF {
		return errInvalidProfiles
	}
	return nil
}

func writeJSONError(w http.ResponseWriter, r *http.Request, status int, message string) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]string{"message": message})
}

func writeJSON(w http.ResponseWriter, value any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	_ = json.NewEncoder(w).Encode(value)
}

type statusRecorder struct {
	http.ResponseWriter
	status int
}

func (r *statusRecorder) WriteHeader(status int) {
	r.status = status
	r.ResponseWriter.WriteHeader(status)
}

func (r *statusRecorder) Write(data []byte) (int, error) {
	if r.status == 0 {
		r.status = http.StatusOK
	}
	return r.ResponseWriter.Write(data)
}
