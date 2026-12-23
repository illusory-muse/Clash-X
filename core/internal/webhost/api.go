package webhost

import (
	"net/http"
	"net/http/httputil"
	"strings"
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

func newAPIHandler(opts options, proxy http.Handler) http.Handler {
	sameOrigin := func(r *http.Request) bool {
		origins := r.Header.Values("Origin")
		if len(origins) != 1 {
			return false
		}
		origin := canonicalOrigin(origins[0])
		return origin != "" && origin == requestOrigin(r, opts.PublicOrigin)
	}
	subscriptions := opts.Subscriptions
	if subscriptions == nil {
		subscriptions = newSubscriptionService()
	}

	cookieAuthorized := func(r *http.Request) bool {
		c, err := r.Cookie(sessionCookieName)
		return err == nil && validSession(c.Value, opts.LoginSecret)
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
		profiles := r.URL.Path == "/api/cx/profiles"
		private := profiles || r.URL.Path == "/api/cx/v1/snapshot"
		if private {
			w.Header().Set("Cache-Control", "no-store")
			w.Header().Set("X-Content-Type-Options", "nosniff")
			w.Header().Set("Cross-Origin-Resource-Policy", "same-origin")
		}
		cookieAuth := cookieAuthorized(r)
		tokenAuth := tokenAuthorized(r)
		if !cookieAuth && !tokenAuth {
			writeJSONError(w, http.StatusUnauthorized, "未登录或登录已过期，请使用启动日志中的登录链接访问")
			return
		}
		cookieOnly := cookieAuth && !tokenAuth
		if private || cookieOnly {
			site := r.Header.Get("Sec-Fetch-Site")
			unsafeMethod := r.Method != http.MethodGet && r.Method != http.MethodHead && r.Method != http.MethodOptions
			upgrade := strings.EqualFold(r.Header.Get("Upgrade"), "websocket")
			checkOrigin := (cookieOnly && (unsafeMethod || upgrade)) || r.Header.Get("Origin") != "" || len(r.Header.Values("Origin")) > 1
			if (site != "" && site != "same-origin" && site != "none") || (checkOrigin && !sameOrigin(r)) {
				writeJSONError(w, http.StatusForbidden, "已拒绝跨站请求")
				return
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
