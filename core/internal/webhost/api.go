package webhost

import (
	"net/http"
	"net/http/httputil"
	"strings"

	"clashx/core/internal/cxcore"
)

// Controller credentials are injected only after the API handler has
// authorized the caller and matched an allowed console operation.
func newControllerProxy(opts options) http.Handler {
	coreAddr := opts.CoreAddr
	return &httputil.ReverseProxy{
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
			// A slash inside a node or provider name is not a path separator.
			out.URL.RawPath = strings.TrimPrefix(in.URL.RawPath, "/api")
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
}

const (
	profilesPath     = "/api/cx/profiles"
	profilesDiffPath = cxcore.WebProfilesDiffPath
)

func checkBrowserRequest(r *http.Request, session webSession, cookieOnly bool) (webSession, bool) {
	site := r.Header.Get("Sec-Fetch-Site")
	if len(r.Header.Values("Sec-Fetch-Site")) > 1 || (site != "" && site != "same-origin" && site != "none") {
		return session, false
	}

	// The console reads profiles before opening WebSockets, whose handshakes
	// may lack Fetch Metadata. A cross-origin page cannot set this custom
	// header because the profiles endpoint never grants CORS preflight.
	upgrade := strings.EqualFold(r.Header.Get("Upgrade"), "websocket")
	claims := r.Header.Values("X-ClashX-Origin")
	if len(claims) > 0 && cookieOnly && r.Method == http.MethodGet && r.URL.Path == profilesPath && !upgrade {
		origin := canonicalOrigin(claims[0])
		if len(claims) != 1 || site == "none" || !strings.HasPrefix(origin, "https://") {
			return session, false
		}
		if session.origin != "" && session.origin != origin {
			return session, false
		}
		session.origin = origin
	}

	origins := r.Header.Values("Origin")
	if len(origins) == 0 || (len(origins) == 1 && origins[0] == "") {
		safe := r.Method == http.MethodGet || r.Method == http.MethodHead || r.Method == http.MethodOptions
		return session, !cookieOnly || (safe && !upgrade)
	}
	expected := session.origin
	if expected == "" {
		expected = requestOrigin(r)
	}
	return session, len(origins) == 1 && expected != "" && canonicalOrigin(origins[0]) == expected
}

func newAPIHandler(opts options, proxy http.Handler) http.Handler {
	subscriptions := opts.Subscriptions
	if subscriptions == nil {
		subscriptions = newSubscriptionService()
	}

	tokenAuthorized := func(r *http.Request) bool {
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

	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		profiles := r.URL.Path == profilesPath || r.URL.Path == profilesDiffPath
		private := profiles || r.URL.Path == "/api/cx/v1/snapshot"
		if private {
			w.Header().Set("Cache-Control", "no-store")
			w.Header().Set("X-Content-Type-Options", "nosniff")
			w.Header().Set("Cross-Origin-Resource-Policy", "same-origin")
		}
		session, cookieAuth := readSession(r, opts.LoginSecret)
		tokenAuth := tokenAuthorized(r)
		if !cookieAuth && !tokenAuth {
			writeJSONError(w, http.StatusUnauthorized, "未登录或登录已过期，请使用启动日志中的登录链接访问")
			return
		}
		cookieOnly := cookieAuth && !tokenAuth
		if private || cookieOnly {
			checked, ok := checkBrowserRequest(r, session, cookieOnly)
			if !ok {
				writeJSONError(w, http.StatusForbidden, "已拒绝跨站请求")
				return
			}
			if checked != session {
				checked.setCookie(w, r, opts.LoginSecret)
			}
		}
		if profiles {
			if opts.Profiles == nil {
				writeJSONError(w, http.StatusServiceUnavailable, "配置库不可用")
				return
			}
			opts.Profiles.ServeHTTP(w, r)
			return
		}
		if r.URL.Path == subscriptionEndpoint {
			subscriptions.serveHTTP(w, r)
			return
		}
		escaped := r.URL.EscapedPath()
		if r.Method == http.MethodPut && (escaped == "/api/configs" || escaped == "/api/configs/") {
			writeJSONError(w, http.StatusConflict, "请通过服务器配置库切换配置")
			return
		}
		if !controllerAllowed(r.Method, escaped) {
			writeJSONError(w, http.StatusForbidden, "该接口不可通过 Web 控制台调用")
			return
		}
		proxy.ServeHTTP(w, r)
	})
}
