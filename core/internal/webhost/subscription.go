package webhost

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"time"
	"unicode"
)

const (
	subscriptionEndpoint            = "/api/cx/subscription"
	maxSubscriptionRequestBytes     = 16 << 10
	maxSubscriptionURLBytes         = 8 << 10
	maxSubscriptionResponseBytes    = 4 << 20
	subscriptionRedirectLimit       = 5
	subscriptionRequestUserAgent    = "clash.meta (ClashX/1.0) mihomo"
	subscriptionRequestTimeout      = 30 * time.Second
	subscriptionConnectTimeout      = 10 * time.Second
	subscriptionHeaderTimeout       = 20 * time.Second
	subscriptionTLSHandshakeTimeout = 10 * time.Second
)

var (
	errSubscriptionBlocked          = errors.New("subscription destination is not public")
	errSubscriptionTooManyRedirects = errors.New("too many subscription redirects")
	errSubscriptionInvalidRedirect  = errors.New("invalid subscription redirect")
)

// subscriptionService fetches a user-supplied subscription URL from the Web
// host itself so the browser is not blocked by the subscription server's CORS
// policy. Its transport pins each DNS lookup to a public address to prevent
// SSRF into loopback, private, link-local or documentation ranges.
type subscriptionService struct {
	client *http.Client
	lookup *subscriptionLookup
}

func newSubscriptionService() *subscriptionService {
	return newSubscriptionServiceWithClient(nil)
}

func newSubscriptionServiceWithClient(client *http.Client) *subscriptionService {
	lookup := newSubscriptionLookup()
	if client == nil {
		dialer := &net.Dialer{
			Timeout:   subscriptionConnectTimeout,
			KeepAlive: 30 * time.Second,
		}
		transport := &http.Transport{
			Proxy:                 nil,
			DialContext:           guardedSubscriptionDial(dialer, lookup),
			ForceAttemptHTTP2:     true,
			MaxIdleConns:          4,
			IdleConnTimeout:       30 * time.Second,
			TLSHandshakeTimeout:   subscriptionTLSHandshakeTimeout,
			ResponseHeaderTimeout: subscriptionHeaderTimeout,
			ExpectContinueTimeout: time.Second,
		}
		client = &http.Client{
			Transport: transport,
			Timeout:   subscriptionRequestTimeout,
		}
	}
	if client.Timeout == 0 {
		client.Timeout = subscriptionRequestTimeout
	}
	if client.CheckRedirect == nil {
		client.CheckRedirect = checkSubscriptionRedirect
	}
	return &subscriptionService{client: client, lookup: lookup}
}

// Non-public special-purpose ranges not covered by IsGlobalUnicast/IsPrivate.
var blockedSubscriptionPrefixes = [...]netip.Prefix{
	netip.MustParsePrefix("0.0.0.0/8"),
	netip.MustParsePrefix("240.0.0.0/4"),
	netip.MustParsePrefix("::/96"),     // IPv4-compatible, not IPv4-mapped
	netip.MustParsePrefix("fec0::/10"), // deprecated site-local
	netip.MustParsePrefix("2001::/32"), // Teredo
	netip.MustParsePrefix("64:ff9b::/96"),
	netip.MustParsePrefix("2002::/16"),
	netip.MustParsePrefix("3fff::/20"),
	netip.MustParsePrefix("100.64.0.0/10"),   // shared address space, also cloud metadata
	netip.MustParsePrefix("192.0.0.0/24"),    // IETF protocol assignments
	netip.MustParsePrefix("192.0.2.0/24"),    // documentation
	netip.MustParsePrefix("198.18.0.0/15"),   // benchmarking
	netip.MustParsePrefix("198.51.100.0/24"), // documentation
	netip.MustParsePrefix("203.0.113.0/24"),  // documentation
	netip.MustParsePrefix("100::/64"),        // discard-only
	netip.MustParsePrefix("64:ff9b:1::/48"),  // local-use NAT64
	netip.MustParsePrefix("2001:2::/48"),     // benchmarking
	netip.MustParsePrefix("2001:10::/28"),    // ORCHID
	netip.MustParsePrefix("2001:20::/28"),    // ORCHIDv2
	netip.MustParsePrefix("2001:db8::/32"),   // documentation
}

func isPublicSubscriptionIP(ip net.IP) bool {
	addr, ok := netip.AddrFromSlice(ip)
	if !ok {
		return false
	}
	addr = addr.Unmap()
	if !addr.IsGlobalUnicast() || addr.IsPrivate() {
		return false
	}
	for _, prefix := range blockedSubscriptionPrefixes {
		if prefix.Contains(addr) {
			return false
		}
	}
	return true
}

func guardedSubscriptionDial(dialer *net.Dialer, lookup *subscriptionLookup) func(context.Context, string, string) (net.Conn, error) {
	return func(ctx context.Context, network, addr string) (net.Conn, error) {
		host, port, err := net.SplitHostPort(addr)
		if err != nil {
			return nil, err
		}
		ips, err := lookup.resolve(ctx, host)
		if err != nil {
			return nil, err
		}
		var lastErr error
		for _, ip := range ips {
			conn, err := dialer.DialContext(ctx, network, net.JoinHostPort(ip.String(), port))
			if err == nil {
				return conn, nil
			}
			lastErr = err
			if ctx.Err() != nil {
				break
			}
		}
		return nil, lastErr
	}
}

func parseSubscriptionURL(raw string) (*url.URL, error) {
	if len(raw) == 0 || len(raw) > maxSubscriptionURLBytes {
		return nil, errors.New("subscription URL length is invalid")
	}
	if strings.IndexFunc(raw, func(r rune) bool { return unicode.IsSpace(r) }) >= 0 {
		return nil, errors.New("subscription URL contains whitespace")
	}
	u, err := url.Parse(raw)
	if err != nil || u.Opaque != "" || u.Host == "" || u.Hostname() == "" {
		return nil, errors.New("subscription URL is invalid")
	}
	if scheme := strings.ToLower(u.Scheme); scheme != "http" && scheme != "https" {
		return nil, errors.New("subscription URL scheme is not HTTP or HTTPS")
	}
	if port := u.Port(); port != "" {
		n, err := strconv.Atoi(port)
		if err != nil || n < 1 || n > 65535 {
			return nil, errors.New("subscription URL port is invalid")
		}
	}
	return u, nil
}

// Static ingress check only. Never resolve an inactive provider or make a
// network request while holding the profile lock. Mihomo owns provider dials;
// unlike subscriptionService, it does not pin DNS answers or redirect targets.
func validStoredSubscriptionURL(raw string, checkHost bool) bool {
	u, err := parseSubscriptionURL(raw)
	if err != nil || !checkHost {
		// Existing profile metadata is inert. Do not make an older library
		// unreadable merely because its subscription URL is no longer public.
		return err == nil
	}
	if strings.HasSuffix(u.Host, ":") {
		return false
	}
	host := strings.TrimSuffix(u.Hostname(), ".")
	if ip := net.ParseIP(host); ip != nil {
		return isPublicSubscriptionIP(ip)
	}
	return !strings.ContainsAny(host, ":%") && strings.Trim(host, "0123456789.") != "" && publicDNSName(host)
}

func checkSubscriptionRedirect(req *http.Request, via []*http.Request) error {
	if len(via) >= subscriptionRedirectLimit {
		return errSubscriptionTooManyRedirects
	}
	if _, err := parseSubscriptionURL(req.URL.String()); err != nil {
		return errSubscriptionInvalidRedirect
	}
	return nil
}

func isSubscriptionTimeout(err error) bool {
	if errors.Is(err, context.DeadlineExceeded) {
		return true
	}
	var netErr net.Error
	return errors.As(err, &netErr) && netErr.Timeout()
}

func (s *subscriptionService) fetch(ctx context.Context, target *url.URL) ([]byte, int, string) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target.String(), nil)
	if err != nil {
		return nil, http.StatusBadRequest, "请输入有效的 HTTP 或 HTTPS 订阅地址"
	}
	req.Header.Set("User-Agent", subscriptionRequestUserAgent)
	req.Header.Set("Accept", "*/*")
	resp, err := s.client.Do(req)
	if err != nil {
		switch {
		case errors.Is(err, errSubscriptionBlocked):
			return nil, http.StatusBadRequest, "订阅地址指向本机、内网或保留地址，服务器已拒绝访问"
		case errors.Is(err, errSubscriptionTooManyRedirects), errors.Is(err, errSubscriptionInvalidRedirect):
			return nil, http.StatusBadRequest, "订阅地址重定向次数过多或跳转地址无效"
		case isSubscriptionTimeout(err):
			return nil, http.StatusGatewayTimeout, "订阅拉取超时，请检查网络或链接"
		default:
			return nil, http.StatusBadGateway, "无法连接订阅地址，请检查链接或服务器网络"
		}
	}
	defer resp.Body.Close()
	if resp.StatusCode < http.StatusOK || resp.StatusCode >= http.StatusMultipleChoices || resp.StatusCode == http.StatusPartialContent {
		return nil, http.StatusBadGateway, fmt.Sprintf("订阅拉取失败：服务器返回 HTTP %d", resp.StatusCode)
	}
	if resp.ContentLength > maxSubscriptionResponseBytes {
		return nil, http.StatusRequestEntityTooLarge, "订阅内容过大（最大 4 MB）"
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxSubscriptionResponseBytes+1))
	if err != nil {
		if isSubscriptionTimeout(err) {
			return nil, http.StatusGatewayTimeout, "订阅拉取超时，请检查网络或链接"
		}
		return nil, http.StatusBadGateway, "读取订阅内容失败，请稍后重试"
	}
	if len(body) > maxSubscriptionResponseBytes {
		return nil, http.StatusRequestEntityTooLarge, "订阅内容过大（最大 4 MB）"
	}
	return body, 0, ""
}

func decodeSubscriptionRequest(w http.ResponseWriter, r *http.Request) (string, int, string) {
	r.Body = http.MaxBytesReader(w, r.Body, maxSubscriptionRequestBytes)
	decoder := json.NewDecoder(r.Body)
	decoder.DisallowUnknownFields()
	var request struct {
		URL string `json:"url"`
	}
	if err := decoder.Decode(&request); err != nil {
		var maxErr *http.MaxBytesError
		if errors.As(err, &maxErr) {
			return "", http.StatusRequestEntityTooLarge, "请求内容过大"
		}
		return "", http.StatusBadRequest, "请求格式错误"
	}
	if err := decoder.Decode(&struct{}{}); err != io.EOF {
		return "", http.StatusBadRequest, "请求格式错误"
	}
	return request.URL, 0, ""
}

func (s *subscriptionService) serveHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", http.MethodPost)
		writeJSONError(w, http.StatusMethodNotAllowed, "仅支持 POST 请求")
		return
	}
	rawURL, status, message := decodeSubscriptionRequest(w, r)
	if status != 0 {
		writeJSONError(w, status, message)
		return
	}
	target, err := parseSubscriptionURL(rawURL)
	if err != nil {
		writeJSONError(w, http.StatusBadRequest, "请输入有效的 HTTP 或 HTTPS 订阅地址")
		return
	}
	body, status, message := s.fetch(r.Context(), target)
	if status != 0 {
		writeJSONError(w, status, message)
		return
	}
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(body)
}
