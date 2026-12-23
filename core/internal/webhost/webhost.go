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

// newHandler serves the Flutter build and the authenticated console API.
func newHandler(opts options) http.Handler {
	public := opts.PublicOrigin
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
