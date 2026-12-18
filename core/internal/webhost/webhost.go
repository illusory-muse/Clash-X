package webhost

import (
	"crypto/hmac"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httputil"
	"path/filepath"
	"strings"
)

const SessionCookieName = "clashx_session"

const sessionLabel = "clashx-web-session-v1"

type Options struct {
	WebDir      string
	CoreAddr    string
	CoreSecret  string
	LoginSecret string
}

// SessionValue derives the HttpOnly cookie value from the login secret.
func SessionValue(loginSecret string) string {
	mac := hmac.New(sha256.New, []byte(loginSecret))
	_, _ = mac.Write([]byte(sessionLabel))
	return hex.EncodeToString(mac.Sum(nil))
}

func constEq(a, b string) bool {
	return subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1
}

func writeJSONError(w http.ResponseWriter, status int, message string) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]string{"message": message})
}

// NewHandler serves the Flutter web build and reverse-proxies /api/* to the
// loopback Mihomo controller, injecting the internal controller secret.
func NewHandler(opts Options) http.Handler {
	session := SessionValue(opts.LoginSecret)
	coreAddr := opts.CoreAddr

	authorized := func(r *http.Request) bool {
		if c, err := r.Cookie(SessionCookieName); err == nil && constEq(c.Value, session) {
			return true
		}
		if h := r.Header.Get("Authorization"); strings.HasPrefix(h, "Bearer ") {
			if constEq(strings.TrimPrefix(h, "Bearer "), opts.LoginSecret) {
				return true
			}
		}
		for _, key := range []string{"token", "secret"} {
			if v := r.URL.Query().Get(key); v != "" && constEq(v, opts.LoginSecret) {
				return true
			}
		}
		return false
	}

	proxy := &httputil.ReverseProxy{
		Rewrite: func(pr *httputil.ProxyRequest) {
			in := pr.In
			out := pr.Out
			out.URL.Scheme = "http"
			out.URL.Host = coreAddr
			stripped := strings.TrimPrefix(in.URL.Path, "/api")
			if stripped == "" {
				stripped = "/"
			}
			out.URL.Path = stripped
			out.URL.RawPath = ""
			q := in.URL.Query()
			q.Del("token")
			q.Del("secret")
			out.URL.RawQuery = q.Encode()
			out.Host = coreAddr
			out.Header.Del("Cookie")
			out.Header.Set("Authorization", "Bearer "+opts.CoreSecret)
		},
		FlushInterval: -1,
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) {
			writeJSONError(w, http.StatusBadGateway, "Clash-X 内核暂时不可用")
		},
	}

	apiHandler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !authorized(r) {
			writeJSONError(w, http.StatusUnauthorized, "未登录或登录已过期，请使用启动日志中的登录链接访问")
			return
		}
		trimmed := strings.TrimSuffix(r.URL.Path, "/")
		if trimmed == "/api/cx/shutdown" {
			writeJSONError(w, http.StatusForbidden, "该接口不可通过 Web 控制台调用")
			return
		}
		proxy.ServeHTTP(w, r)
	})

	fileServer := http.FileServer(http.Dir(opts.WebDir))
	staticHandler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/") && r.URL.Path != "/" {
			http.NotFound(w, r)
			return
		}
		ext := strings.ToLower(filepath.Ext(r.URL.Path))
		switch ext {
		case ".wasm":
			w.Header().Set("Content-Type", "application/wasm")
		case ".js", ".mjs":
			w.Header().Set("Content-Type", "text/javascript; charset=utf-8")
		case ".json":
			w.Header().Set("Content-Type", "application/json; charset=utf-8")
		}
		if r.URL.Path == "/" || r.URL.Path == "/index.html" {
			w.Header().Set("Cache-Control", "no-cache")
		}
		fileServer.ServeHTTP(w, r)
	})

	rootHandler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/" {
			q := r.URL.Query()
			candidate := q.Get("token")
			if candidate == "" {
				candidate = q.Get("secret")
			}
			if candidate != "" {
				if !constEq(candidate, opts.LoginSecret) {
					http.Error(w, "登录链接无效或密钥不正确，请查看 Clash-X 启动日志中的最新登录链接。", http.StatusUnauthorized)
					return
				}
				cookie := &http.Cookie{
					Name:     SessionCookieName,
					Value:    session,
					Path:     "/",
					MaxAge:   30 * 24 * 3600,
					HttpOnly: true,
					SameSite: http.SameSiteLaxMode,
					Secure:   r.TLS != nil || strings.EqualFold(r.Header.Get("X-Forwarded-Proto"), "https"),
				}
				http.SetCookie(w, cookie)
				out := q
				out.Del("token")
				out.Del("secret")
				target := "/"
				if enc := out.Encode(); enc != "" {
					target += "?" + enc
				}
				http.Redirect(w, r, target, http.StatusFound)
				return
			}
		}
		staticHandler.ServeHTTP(w, r)
	})

	mux := http.NewServeMux()
	mux.Handle("/api/", apiHandler)
	mux.Handle("/", rootHandler)
	return mux
}

// LoginURL builds the one-click login link printed by the web host.
func LoginURL(baseURL, token string) string {
	base := strings.TrimRight(baseURL, "/")
	if base == "" {
		base = "http://127.0.0.1:8080"
	}
	return base + "/?token=" + token
}
