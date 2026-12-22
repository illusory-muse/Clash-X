package webhost

import (
	"crypto/hmac"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"io/fs"
	"net"
	"net/http"
	"net/http/httputil"
	"net/netip"
	"net/url"
	"path"
	"strconv"
	"strings"
	"time"

	"golang.org/x/net/idna"
)

const sessionCookieName = "clashx_session"

const sessionLife = 30 * 24 * time.Hour

type options struct {
	Files         fs.FS
	CoreAddr      string
	CoreSecret    string
	LoginSecret   string
	PublicOrigin  string
	Subscriptions *subscriptionService
	Profiles      http.Handler
}

func sessionValue(loginSecret string) string {
	return sessionUntil(loginSecret, time.Now().Add(sessionLife).Unix())
}

func sessionUntil(loginSecret string, expiry int64) string {
	until := strconv.FormatInt(expiry, 10)
	mac := hmac.New(sha256.New, []byte(loginSecret))
	_, _ = mac.Write([]byte("clashx-web-session-v2:" + until))
	return until + "." + hex.EncodeToString(mac.Sum(nil))
}

func validSession(value, secret string) bool {
	part, _, ok := strings.Cut(value, ".")
	until, err := strconv.ParseInt(part, 10, 64)
	return ok && err == nil && until > time.Now().Unix() && constEq(value, sessionUntil(secret, until))
}

func constEq(a, b string) bool {
	return subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1
}

func writeJSONError(w http.ResponseWriter, status int, message string) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]string{"message": message})
}

func restrictedWebPath(value string) bool {
	clean := path.Clean("/" + strings.TrimPrefix(value, "/"))
	for _, prefix := range []string{
		"/api/cx/shutdown",
		"/api/restart",
		"/api/upgrade",
		"/api/configs/geo",
	} {
		if clean == prefix || strings.HasPrefix(clean, prefix+"/") {
			return true
		}
	}
	return false
}

// Match browser IDN lookup while allowing intranet hosts with underscores.
var originIDNA = idna.New(
	idna.MapForLookup(), idna.BidiRule(), idna.StrictDomainName(false),
	idna.CheckHyphens(false), idna.VerifyDNSLength(true),
)

// Compare only complete HTTP origins. Always joining the port also keeps IPv6
// brackets consistent when a browser omits the scheme's default port.
func canonicalOrigin(raw string) string {
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() == "" || u.User != nil || u.Path != "" || strings.ContainsAny(raw, "?#,") || strings.HasSuffix(u.Host, ":") {
		return ""
	}
	port := u.Port()
	switch u.Scheme {
	case "http":
		if port == "" {
			port = "80"
		}
	case "https":
		if port == "" {
			port = "443"
		}
	default:
		return ""
	}
	portNumber, err := strconv.ParseUint(port, 10, 16)
	if err != nil || portNumber == 0 {
		return ""
	}
	host := u.Hostname()
	if strings.HasPrefix(u.Host, "[") || strings.Contains(host, ":") {
		ip, err := netip.ParseAddr(host)
		if err != nil || !ip.Is6() || ip.Zone() != "" || !strings.HasPrefix(u.Host, "[") {
			return ""
		}
		host = ip.String()
	} else {
		host, err = originIDNA.ToASCII(host)
		if err != nil || host == "" || strings.Trim(host, "abcdefghijklmnopqrstuvwxyz0123456789-._") != "" {
			return ""
		}
	}
	return u.Scheme + "://" + net.JoinHostPort(host, strconv.FormatUint(portNumber, 10))
}

func requestOrigin(r *http.Request, public string) string {
	scheme := "http"
	if r.TLS != nil {
		scheme = "https"
	}
	direct := canonicalOrigin(scheme + "://" + r.Host)
	protos, hosts := r.Header.Values("X-Forwarded-Proto"), r.Header.Values("X-Forwarded-Host")
	if len(protos)+len(hosts) == 0 || len(protos) > 1 || len(hosts) > 1 {
		return direct
	}
	if len(protos) == 1 {
		if !strings.EqualFold(protos[0], "http") && !strings.EqualFold(protos[0], "https") {
			return direct
		}
		if r.TLS == nil {
			scheme = strings.ToLower(protos[0])
		}
	}
	host := r.Host
	if len(hosts) == 1 {
		host = hosts[0]
	}
	// An off-box reverse proxy must match the operator's explicit public
	// origin. A same-host TLS terminator may also preserve the original Host.
	forwarded := canonicalOrigin(scheme + "://" + host)
	peer, _ := netip.ParseAddrPort(r.RemoteAddr)
	if forwarded != "" && (forwarded == public || peer.Addr().IsLoopback() && host == r.Host) {
		return forwarded
	}
	return direct
}

// newHandler serves the Flutter web build and reverse-proxies /api/* to the
// loopback Mihomo controller, injecting the internal controller secret.
func newHandler(opts options) http.Handler {
	public := opts.PublicOrigin
	sameOrigin := func(r *http.Request) bool {
		origins := r.Header.Values("Origin")
		if len(origins) != 1 {
			return false
		}
		origin := canonicalOrigin(origins[0])
		return origin != "" && origin == requestOrigin(r, public)
	}
	coreAddr := opts.CoreAddr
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

	apiHandler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		profiles := r.URL.Path == "/api/cx/profiles"
		if profiles {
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
		if profiles || cookieOnly {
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
		if restrictedWebPath(r.URL.Path) || restrictedWebPath(r.URL.EscapedPath()) {
			writeJSONError(w, http.StatusForbidden, "该接口不可通过 Web 控制台调用")
			return
		}
		proxy.ServeHTTP(w, r)
	})

	fileServer := http.FileServerFS(opts.Files)
	staticHandler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/") && r.URL.Path != "/" {
			http.NotFound(w, r)
			return
		}
		ext := strings.ToLower(path.Ext(r.URL.Path))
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
		if r.URL.Path != "/" {
			staticHandler.ServeHTTP(w, r)
			return
		}
		q := r.URL.Query()
		candidate := q.Get("token")
		if candidate == "" {
			candidate = q.Get("secret")
		}
		if candidate == "" {
			staticHandler.ServeHTTP(w, r)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Referrer-Policy", "no-referrer")
		if !constEq(candidate, opts.LoginSecret) {
			http.Error(w, "登录链接无效或密钥不正确，请查看 Clash-X 启动日志中的最新登录链接。", http.StatusUnauthorized)
			return
		}
		http.SetCookie(w, &http.Cookie{
			Name:     sessionCookieName,
			Value:    sessionValue(opts.LoginSecret),
			Path:     "/",
			MaxAge:   int(sessionLife / time.Second),
			HttpOnly: true,
			SameSite: http.SameSiteLaxMode,
			Secure:   r.TLS != nil || strings.HasPrefix(requestOrigin(r, public), "https://"),
		})
		q.Del("token")
		q.Del("secret")
		target := "/"
		if enc := q.Encode(); enc != "" {
			target += "?" + enc
		}
		http.Redirect(w, r, target, http.StatusFound)
	})

	mux := http.NewServeMux()
	mux.Handle("/api/", apiHandler)
	mux.Handle("/", rootHandler)
	return mux
}

func loginURL(baseURL, token string) string {
	base := strings.TrimRight(baseURL, "/")
	if base == "" {
		base = "http://127.0.0.1:8080"
	}
	return base + "/?token=" + url.QueryEscape(token)
}
