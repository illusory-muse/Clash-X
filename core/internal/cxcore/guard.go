package cxcore

import (
	"bytes"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"io"
	"path"
	"path/filepath"
	"strings"
	"sync"
	"unicode/utf8"

	"github.com/metacubex/http"
	C "github.com/metacubex/mihomo/constant"

	"clashx/core/internal/storage"
)

const maxControllerBody = 16 << 20

// These exact GET handlers finish serializing their single JSON snapshot
// before the first body write. Release the lock before the socket can block,
// without copying a second large proxy or connection list into memory.
type snapshotWriter struct {
	http.ResponseWriter
	release func()
}

func (w snapshotWriter) Write(data []byte) (int, error) {
	w.release()
	return w.ResponseWriter.Write(data)
}

func singleSnapshot(r *http.Request) bool {
	if r.Method != http.MethodGet {
		return false
	}
	switch r.URL.EscapedPath() {
	case "/proxies", "/providers/proxies", "/connections", "/configs", "/cx/v1/snapshot", "/cx/info", "/version":
		return true
	}
	return false
}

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

// The upstream router also authenticates requests, but it runs *after* our
// control-plane middleware. No body read, path lookup or lock may precede this.
func authorized(r *http.Request, secret string) bool {
	token, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	if r.Method == http.MethodGet && strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
		if v := r.URL.Query().Get("token"); v != "" {
			token, ok = v, true
		}
	}
	return ok && secret != "" && subtle.ConstantTimeCompare([]byte(token), []byte(secret)) == 1
}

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
			next.ServeHTTP(w, r)
			return
		}
		if r.Method == http.MethodGet {
			if target, ok := matchDelayTarget(r.URL.EscapedPath()); ok {
				c.probeDelay(w, r, target)
				return
			}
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
		if mutate {
			coreMu.Lock()
			defer coreMu.Unlock()
		} else if singleSnapshot(r) {
			coreMu.RLock()
			release := sync.OnceFunc(coreMu.RUnlock)
			defer release()
			w = snapshotWriter{w, release}
		} else {
			coreMu.RLock()
			defer coreMu.RUnlock()
		}
		if currentController != c || r.Context().Err() != nil {
			writeJSONError(w, r, http.StatusServiceUnavailable, "内核已停止或会话已更换")
			return
		}
		if endpoint == "/cx/v1/snapshot" && r.Method == http.MethodGet {
			c.snapshot(w, r)
			return
		}
		if !mutate {
			next.ServeHTTP(w, r)
			return
		}
		if c.runtime.uncertain {
			writeMutationError(w, r, errRestoreRuntime)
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
		if c.web == nil && !c.mobile {
			c.control.Supersede()
		}
		if endpoint == "/cx/mode" {
			if c.web != nil {
				writeJSONError(w, r, http.StatusForbidden, "请通过配置接口修改模式")
				return
			}
			next.ServeHTTP(w, r)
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
			c.probes.interrupt()
			cfg, err := parseRuntime(raw)
			if err != nil {
				writeJSONError(w, r, 400, "配置无效，未应用")
				return
			}
			if err = c.runtime.replace(cfg, r.Context().Err); err != nil {
				writeMutationError(w, r, err)
				return
			}
		case http.MethodPatch:
			var patch runtimePatch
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
			} else if err := c.runtime.patch(patch, r.Context().Err); err != nil {
				writeMutationError(w, r, err)
				return
			}
		default:
			writeJSONError(w, r, http.StatusMethodNotAllowed, "不支持的请求方法")
			return
		}
		w.WriteHeader(http.StatusNoContent)
	})
}

func writeMutationError(w http.ResponseWriter, r *http.Request, err error) {
	switch {
	case errors.Is(err, errRestoreRuntime):
		writeJSONError(w, r, 500, errRestoreRuntime.Error())
	case errors.Is(err, errPublish):
		writeJSONError(w, r, 500, "无法保存配置，已恢复上次配置")
	case errors.Is(err, errRevision):
		writeJSONError(w, r, 409, errRevision.Error())
	case errors.Is(err, errListener):
		writeJSONError(w, r, 409, "配置已恢复，"+err.Error())
	default:
		writeJSONError(w, r, 400, "不支持的配置变更")
	}
}

func readConfigPath(name string, limit int64) ([]byte, error) {
	if name == "" {
		name = C.Path.Config()
	}
	if !filepath.IsAbs(name) || !C.Path.IsSafePath(name) {
		return nil, errInvalidProfiles
	}
	root, err := storage.OpenExistingRoot(C.Path.HomeDir())
	if err != nil {
		return nil, err
	}
	defer root.Close()
	rel, err := filepath.Rel(C.Path.HomeDir(), name)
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
