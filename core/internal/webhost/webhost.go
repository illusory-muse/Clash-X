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
	Subscriptions *subscriptionService
	Profiles      http.Handler
}

// The optional HTTPS origin belongs to this browser's session only. Keeping
// the original expiry and signing the suffix preserves existing login cookies.
type webSession struct {
	expires int64
	origin  string
}

func newSession() webSession {
	return webSession{expires: time.Now().Add(sessionLife).Unix()}
}

func (s webSession) value(secret string) string {
	until := strconv.FormatInt(s.expires, 10)
	suffix := ""
	if s.origin != "" {
		suffix = "|" + s.origin
	}
	mac := hmac.New(sha256.New, []byte(secret))
	_, _ = mac.Write([]byte("clashx-web-session-v2:" + until + suffix))
	return until + "." + hex.EncodeToString(mac.Sum(nil)) + suffix
}

func readSession(r *http.Request, secret string) (webSession, bool) {
	c, err := r.Cookie(sessionCookieName)
	if err != nil {
		return webSession{}, false
	}
	token, origin, _ := strings.Cut(c.Value, "|")
	part, _, _ := strings.Cut(token, ".")
	expires, err := strconv.ParseInt(part, 10, 64)
	s := webSession{expires: expires, origin: origin}
	if err != nil || expires <= time.Now().Unix() || !constEq(c.Value, s.value(secret)) {
		return webSession{}, false
	}
	return s, true
}

func (s webSession) setCookie(w http.ResponseWriter, r *http.Request, secret string) {
	// A TLS terminator's hint can tighten the cookie, never authorize a host.
	http.SetCookie(w, &http.Cookie{
		Name:     sessionCookieName,
		Value:    s.value(secret),
		Path:     "/",
		MaxAge:   int(s.expires - time.Now().Unix()),
		HttpOnly: true,
		SameSite: http.SameSiteLaxMode,
		Secure:   s.origin != "" || r.TLS != nil || forwardedHTTPS(r),
	})
}

func constEq(a, b string) bool {
	return subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1
}

func writeJSONError(w http.ResponseWriter, status int, message string) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]string{"message": message})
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

func forwardedHTTPS(r *http.Request) bool {
	protos := r.Header.Values("X-Forwarded-Proto")
	return len(protos) == 1 && strings.EqualFold(protos[0], "https")
}

// Direct clients and a local TLS terminator retaining Host need no handshake.
func requestOrigin(r *http.Request) string {
	peer, _ := netip.ParseAddrPort(r.RemoteAddr)
	scheme := "http"
	if r.TLS != nil || peer.Addr().IsLoopback() && forwardedHTTPS(r) {
		scheme = "https"
	}
	return canonicalOrigin(scheme + "://" + r.Host)
}

// newHandler serves the Flutter build and the authenticated console API.
func newHandler(opts options) http.Handler {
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
		newSession().setCookie(w, r, opts.LoginSecret)
		q.Del("token")
		q.Del("secret")
		target := "/"
		if enc := q.Encode(); enc != "" {
			target += "?" + enc
		}
		http.Redirect(w, r, target, http.StatusFound)
	})

	mux := http.NewServeMux()
	mux.Handle("/api/", newAPIHandler(opts, newControllerProxy(opts)))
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
