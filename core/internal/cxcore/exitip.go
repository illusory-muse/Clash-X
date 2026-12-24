package cxcore

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	stdhttp "net/http"
	"net/url"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"golang.org/x/net/proxy"
)

type exitProxySnapshot struct {
	bindAddress string
	allowLan    bool
	mixedPort   int
	socksPort   int
	httpPort    int
	users       []exitUser
}

var exitProxy atomic.Pointer[exitProxySnapshot]

type exitUser struct{ user, pass string }

func recordExitProxy(cfg *RuntimeConfig) {
	if cfg == nil {
		exitProxy.Store(nil)
		return
	}
	var users []exitUser
	for _, entry := range cfg.Auth {
		if user, pass, ok := strings.Cut(entry, ":"); ok {
			users = append(users, exitUser{user, pass})
		}
	}
	exitProxy.Store(&exitProxySnapshot{
		bindAddress: cfg.BindAddress,
		allowLan:    cfg.AllowLan,
		mixedPort:   cfg.MixedPort,
		socksPort:   cfg.SocksPort,
		httpPort:    cfg.Port,
		users:       users,
	})
}

func localProxyHost(host string) bool {
	ip := net.ParseIP(host)
	if ip == nil {
		return false
	}
	if ip.IsLoopback() {
		return true
	}
	addrs, err := net.InterfaceAddrs()
	if err != nil {
		return false
	}
	for _, a := range addrs {
		if v, ok := a.(*net.IPNet); ok && v.IP.Equal(ip) {
			return true
		}
	}
	return false
}

func exitProxyDialAddress(s *exitProxySnapshot) (network, address string, httpMode bool, authInfo *proxy.Auth, err error) {
	port := 0
	switch {
	case s.mixedPort > 0:
		network, port = "tcp", s.mixedPort
	case s.socksPort > 0:
		network, port = "tcp", s.socksPort
	case s.httpPort > 0:
		network, port, httpMode = "tcp", s.httpPort, true
	default:
		return "", "", false, nil, fmt.Errorf("内核未开启本地代理端口，无法探测出口")
	}
	host := strings.Trim(s.bindAddress, "[]")
	if !s.allowLan || host == "" || host == "localhost" {
		host = "127.0.0.1"
	} else {
		switch host {
		case "*", "0.0.0.0":
			host = "127.0.0.1"
		case "::":
			host = "::1"
		}
	}
	if len(s.users) > 0 {
		authInfo = &proxy.Auth{User: s.users[0].user, Password: s.users[0].pass}
	}
	return network, net.JoinHostPort(host, strconv.Itoa(port)), httpMode, authInfo, nil
}

type exitIPResponse struct {
	IP          string `json:"ip"`
	Region      string `json:"region"`
	Country     string `json:"country"`
	CountryCode string `json:"countryCode"`
	City        string `json:"city"`
	Source      string `json:"source"`
}

type geoProvider struct {
	name  string
	url   string
	parse func(body []byte) (*exitIPResponse, error)
}

var geoProviders = []geoProvider{
	{
		name: "ipwho.is",
		url:  "https://ipwho.is/",
		parse: func(body []byte) (*exitIPResponse, error) {
			var v struct {
				Success     bool   `json:"success"`
				IP          string `json:"ip"`
				Country     string `json:"country"`
				CountryCode string `json:"country_code"`
				City        string `json:"city"`
			}
			if err := json.Unmarshal(body, &v); err != nil {
				return nil, err
			}
			if !v.Success || v.IP == "" {
				return nil, fmt.Errorf("provider returned no ip")
			}
			return &exitIPResponse{IP: v.IP, Country: v.Country, CountryCode: v.CountryCode, City: v.City}, nil
		},
	},
	{
		name: "ip.sb",
		url:  "https://api.ip.sb/geoip",
		parse: func(body []byte) (*exitIPResponse, error) {
			var v struct {
				IP          string `json:"ip"`
				Country     string `json:"country"`
				CountryCode string `json:"country_code"`
				City        string `json:"city"`
			}
			if err := json.Unmarshal(body, &v); err != nil {
				return nil, err
			}
			if v.IP == "" {
				return nil, fmt.Errorf("provider returned no ip")
			}
			return &exitIPResponse{IP: v.IP, Country: v.Country, CountryCode: v.CountryCode, City: v.City}, nil
		},
	},
	{
		name: "ipinfo.io",
		url:  "https://ipinfo.io/json",
		parse: func(body []byte) (*exitIPResponse, error) {
			var v struct {
				IP      string `json:"ip"`
				Country string `json:"country"`
				City    string `json:"city"`
				Region  string `json:"region"`
			}
			if err := json.Unmarshal(body, &v); err != nil {
				return nil, err
			}
			if v.IP == "" {
				return nil, fmt.Errorf("provider returned no ip")
			}
			name := v.City
			if name == "" {
				name = v.Region
			}
			return &exitIPResponse{IP: v.IP, Country: name, CountryCode: v.Country, City: v.City}, nil
		},
	},
}

func handleExitIP(w stdhttp.ResponseWriter, r *stdhttp.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 14*time.Second)
	defer cancel()
	direct := r.URL.Query().Get("direct") == "1"
	result, err := detectExitIP(ctx, direct)
	if err != nil {
		writeJSONError(w, r, stdhttp.StatusBadGateway, err.Error())
		return
	}
	writeJSON(w, result)
}

func detectExitIP(ctx context.Context, direct bool) (*exitIPResponse, error) {
	transport := &stdhttp.Transport{
		DisableKeepAlives: true,
		ForceAttemptHTTP2: false,
		DialContext:       (&net.Dialer{Timeout: 4 * time.Second}).DialContext,
	}
	if !direct {
		snapshot := exitProxy.Load()
		if snapshot == nil {
			return nil, fmt.Errorf("代理监听未就绪")
		}
		network, address, httpMode, authInfo, err := exitProxyDialAddress(snapshot)
		if err != nil {
			return nil, err
		}
		host, _, err := net.SplitHostPort(address)
		if err != nil || !localProxyHost(host) {
			return nil, fmt.Errorf("代理地址不是本机监听地址")
		}
		if httpMode {
			proxyURL := &url.URL{Scheme: "http", Host: address}
			if authInfo != nil {
				proxyURL.User = url.UserPassword(authInfo.User, authInfo.Password)
			}
			transport.Proxy = stdhttp.ProxyURL(proxyURL)
		} else {
			dialer, err := proxy.SOCKS5(network, address, authInfo, &net.Dialer{Timeout: 4 * time.Second})
			if err != nil {
				return nil, fmt.Errorf("初始化代理拨号失败: %w", err)
			}
			contextDialer, ok := dialer.(proxy.ContextDialer)
			if !ok {
				return nil, fmt.Errorf("代理拨号器不支持上下文")
			}
			transport.DialContext = contextDialer.DialContext
		}
	}
	client := &stdhttp.Client{Transport: transport, Timeout: 5 * time.Second}

	var lastErr error
	for _, provider := range geoProviders {
		req, err := stdhttp.NewRequestWithContext(ctx, stdhttp.MethodGet, provider.url, nil)
		if err != nil {
			lastErr = err
			continue
		}
		req.Header.Set("User-Agent", "ClashX/1.0 (concord)")
		req.Header.Set("Accept", "application/json")
		resp, err := client.Do(req)
		if err != nil {
			lastErr = err
			continue
		}
		body, readErr := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
		_ = resp.Body.Close()
		if readErr != nil {
			lastErr = readErr
			continue
		}
		if resp.StatusCode < 200 || resp.StatusCode >= 300 {
			lastErr = fmt.Errorf("%s 返回 HTTP %d", provider.name, resp.StatusCode)
			continue
		}
		parsed, parseErr := provider.parse(body)
		if parseErr != nil {
			lastErr = parseErr
			continue
		}
		parsed.Source = provider.name
		parsed.Region = formatRegion(parsed.CountryCode, parsed.Country)
		return parsed, nil
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("所有出口探测服务均不可用")
	}
	return nil, fmt.Errorf("出口探测失败: %s", lastErr.Error())
}

func formatRegion(countryCode, country string) string {
	cc := strings.ToUpper(strings.TrimSpace(countryCode))
	name := strings.TrimSpace(country)
	switch {
	case cc != "" && name != "":
		return cc + " · " + name
	case name != "":
		return name
	case cc != "":
		return cc
	default:
		return "未知地区"
	}
}
