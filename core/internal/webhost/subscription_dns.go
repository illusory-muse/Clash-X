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
	"strings"
	"time"
)

const maxDOHResponseBytes = 64 << 10

type dohEndpoint struct {
	base   string
	ips    []string
	client *http.Client
}

type subscriptionLookup struct {
	system    func(context.Context, string) ([]net.IPAddr, error)
	endpoints []dohEndpoint
}

func newSubscriptionLookup() *subscriptionLookup {
	lookup := &subscriptionLookup{system: net.DefaultResolver.LookupIPAddr}
	for _, candidate := range []dohEndpoint{
		{base: "https://dns.alidns.com/resolve", ips: []string{"223.5.5.5", "223.6.6.6"}},
		{base: "https://doh.pub/dns-query", ips: []string{"1.12.12.12", "120.53.53.53"}},
		{base: "https://dns.google/resolve", ips: []string{"8.8.8.8", "8.8.4.4"}},
	} {
		bootstrap := append([]string(nil), candidate.ips...)
		dialer := &net.Dialer{Timeout: 4 * time.Second, KeepAlive: 30 * time.Second}
		transport := &http.Transport{
			Proxy: nil,
			DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
				_, port, err := net.SplitHostPort(addr)
				if err != nil {
					return nil, err
				}
				var lastErr error
				for _, ip := range bootstrap {
					conn, err := dialer.DialContext(ctx, network, net.JoinHostPort(ip, port))
					if err == nil {
						return conn, nil
					}
					lastErr = err
					if ctx.Err() != nil {
						break
					}
				}
				return nil, lastErr
			},
			ForceAttemptHTTP2:     true,
			TLSHandshakeTimeout:   5 * time.Second,
			ResponseHeaderTimeout: 5 * time.Second,
		}
		candidate.client = &http.Client{Transport: transport, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
		lookup.endpoints = append(lookup.endpoints, candidate)
	}
	return lookup
}

func allowedPublicIPs(ips []net.IP) []net.IP {
	seen := make(map[string]struct{}, len(ips))
	allowed := make([]net.IP, 0, len(ips))
	for _, ip := range ips {
		if !isPublicSubscriptionIP(ip) {
			continue
		}
		key := ip.String()
		if _, ok := seen[key]; ok {
			continue
		}
		seen[key] = struct{}{}
		allowed = append(allowed, ip)
	}
	return allowed
}

var fakeIPRange = netip.MustParsePrefix("198.18.0.0/15")

func publicDNSName(host string) bool {
	name := strings.ToLower(strings.TrimSuffix(host, "."))
	if !strings.Contains(name, ".") {
		return false
	}
	for _, suffix := range []string{".local", ".localhost", ".lan", ".internal", ".home", ".home.arpa", ".onion", ".corp"} {
		if strings.HasSuffix(name, suffix) {
			return false
		}
	}
	return true
}

// Never forward private resolver answers or local names to a public resolver.
func needsPublicLookup(host string, ips []net.IP) bool {
	if len(ips) == 0 || !publicDNSName(host) {
		return false
	}
	for _, ip := range ips {
		addr, ok := netip.AddrFromSlice(ip)
		if !ok || !fakeIPRange.Contains(addr.Unmap()) {
			return false
		}
	}
	return true
}

func (l *subscriptionLookup) resolve(ctx context.Context, host string) ([]net.IP, error) {
	if ip := net.ParseIP(host); ip != nil {
		if !isPublicSubscriptionIP(ip) {
			return nil, errSubscriptionBlocked
		}
		return []net.IP{ip}, nil
	}
	addrs, err := l.system(ctx, host)
	if err != nil {
		return nil, err
	}
	ips := make([]net.IP, 0, len(addrs))
	for _, item := range addrs {
		ips = append(ips, item.IP)
	}
	if allowed := allowedPublicIPs(ips); len(allowed) > 0 {
		return allowed, nil
	}
	if !needsPublicLookup(host, ips) {
		return nil, errSubscriptionBlocked
	}
	public, dohErr := l.lookupPublicDOH(ctx, host)
	if allowed := allowedPublicIPs(public); len(allowed) > 0 {
		return allowed, nil
	}
	if dohErr != nil {
		return nil, fmt.Errorf("%w: public DNS unavailable: %v", errSubscriptionBlocked, dohErr)
	}
	return nil, errSubscriptionBlocked
}

type dohJSONAnswer struct {
	Type int    `json:"type"`
	Data string `json:"data"`
}

type dohJSONResponse struct {
	Status int             `json:"Status"`
	Answer []dohJSONAnswer `json:"Answer"`
}

func (l *subscriptionLookup) queryDOH(ctx context.Context, endpoint dohEndpoint, host, qtype string) ([]net.IP, error) {
	u, err := url.Parse(endpoint.base)
	if err != nil {
		return nil, err
	}
	query := u.Query()
	query.Set("name", host)
	query.Set("type", qtype)
	u.RawQuery = query.Encode()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "application/dns-json")
	resp, err := endpoint.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("DoH HTTP %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxDOHResponseBytes+1))
	if err != nil {
		return nil, err
	}
	if len(body) > maxDOHResponseBytes {
		return nil, errors.New("DoH response too large")
	}
	var parsed dohJSONResponse
	if err := json.Unmarshal(body, &parsed); err != nil {
		return nil, err
	}
	if parsed.Status != 0 {
		if parsed.Status == 3 {
			return nil, nil
		}
		return nil, fmt.Errorf("DoH status %d", parsed.Status)
	}
	wantType := 1
	if strings.EqualFold(qtype, "AAAA") {
		wantType = 28
	}
	ips := make([]net.IP, 0, len(parsed.Answer))
	for _, answer := range parsed.Answer {
		if answer.Type != wantType {
			continue
		}
		if ip := net.ParseIP(answer.Data); ip != nil {
			ips = append(ips, ip)
		}
	}
	return ips, nil
}

func (l *subscriptionLookup) lookupPublicDOH(ctx context.Context, host string) ([]net.IP, error) {
	var lastErr error
	for _, endpoint := range l.endpoints {
		if endpoint.client == nil {
			continue
		}
		attemptCtx, cancel := context.WithTimeout(ctx, 4*time.Second)
		var ips []net.IP
		var attemptErr error
		for _, qtype := range []string{"A", "AAAA"} {
			resolved, err := l.queryDOH(attemptCtx, endpoint, host, qtype)
			if err != nil {
				attemptErr = err
				break
			}
			ips = append(ips, resolved...)
		}
		cancel()
		if allowed := allowedPublicIPs(ips); len(allowed) > 0 {
			return allowed, nil
		}
		if attemptErr != nil {
			lastErr = attemptErr
		}
	}
	return nil, lastErr
}
