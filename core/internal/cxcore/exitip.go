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

	"github.com/metacubex/chi/render"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/component/auth"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/hub/executor"
	"golang.org/x/net/proxy"
)

type exitProxySnapshot struct {
	bindAddress string
	allowLan    bool
	mixedPort   int
	socksPort   int
	httpPort    int
	users       []auth.AuthUser
}

var exitProxy atomic.Pointer[exitProxySnapshot]

func recordExitProxy(g *config.General, users []auth.AuthUser) {
	if g == nil {
		exitProxy.Store(nil)
		return
	}
	var saved []auth.AuthUser
	if len(users) > 0 {
		saved = append([]auth.AuthUser(nil), users...)
	}
	exitProxy.Store(&exitProxySnapshot{
		bindAddress: g.BindAddress,
		allowLan:    g.AllowLan,
		mixedPort:   g.MixedPort,
		socksPort:   g.SocksPort,
		httpPort:    g.Port,
		users:       saved,
	})
}

func updateExitProxyFromExecutor(users []auth.AuthUser, replaceUsers bool) {
	if !replaceUsers {
		users = nil
		if old := exitProxy.Load(); old != nil {
			users = old.users
		}
	}
	recordExitProxy(executor.GetGeneral(), users)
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
	host := s.bindAddress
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
		authInfo = &proxy.Auth{User: s.users[0].User, Password: s.users[0].Pass}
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

func handleExitIP(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 14*time.Second)
	defer cancel()
	direct := r.URL.Query().Get("direct") == "1"
	result, err := detectExitIP(ctx, direct)
	if err != nil {
		writeJSONError(w, r, stdhttp.StatusBadGateway, err.Error())
		return
	}
	render.JSON(w, r, result)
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
			snapshot = &exitProxySnapshot{}
			if general := executor.GetGeneral(); general != nil {
				snapshot.bindAddress = general.BindAddress
				snapshot.allowLan = general.AllowLan
				snapshot.mixedPort = general.MixedPort
				snapshot.socksPort = general.SocksPort
				snapshot.httpPort = general.Port
			}
		}
		network, address, httpMode, authInfo, err := exitProxyDialAddress(snapshot)
		if err != nil {
			return nil, err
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
		req.Header.Set("User-Agent", "ClashX/1.0 (mihomo)")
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
