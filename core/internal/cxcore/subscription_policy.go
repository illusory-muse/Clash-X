package cxcore

import (
	"errors"
	"net/url"
	"reflect"
	"strconv"
	"strings"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
)

// ParseSubscriptionURL checks syntax only. Network and host policies are
// platform-specific: the Web server must not fetch private destinations.
func ParseSubscriptionURL(raw string) (*url.URL, error) {
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() == "" {
		return nil, errors.New("subscription URL is invalid")
	}
	if u.Scheme != "http" && u.Scheme != "https" {
		return nil, errors.New("subscription URL scheme is not HTTP or HTTPS")
	}
	if port := u.Port(); port != "" {
		n, err := strconv.ParseUint(port, 10, 16)
		if err != nil || n == 0 {
			return nil, errors.New("subscription URL port is invalid")
		}
	}
	return u, nil
}

// Inactive subscriptions must be checked without constructing adapters or
// fetching remote providers. The full Mihomo parser runs only on activation.
func (s *WebProfiles) validSubscription(fields map[string]any) bool {
	usable := false
	for name, section := range fields {
		switch strings.ToLower(name) {
		case "code", "error", "errors", "status", "success", "message":
			return false
		}
		if section == nil {
			continue // empty YAML sections do not count as a usable subscription
		}
		switch name {
		case "rules", "proxies", "proxy-groups":
			items, ok := section.([]any)
			if !ok {
				return false
			}
			for _, item := range items {
				if name == "rules" {
					if !validRule(asText(item)) {
						return false
					}
				} else if !namedEntry(item) {
					return false
				}
				usable = true
			}
		case "proxy-providers", "rule-providers":
			providers, ok := section.(map[string]any)
			if !ok {
				return false
			}
			for id, item := range providers {
				node, ok := item.(map[string]any)
				if !ok || strings.TrimSpace(id) == "" || !s.validProvider(node, name == "rule-providers") {
					return false
				}
				usable = true
			}
		}
	}
	return usable
}

// Check the effective document before ParseRawConfig, which installs GeoX URLs
// temporarily and can initialize providers and geodata while parsing rules.
func validSubscriptionHost(raw, defaults *config.RawConfig) bool {
	if raw.AllowLan || raw.Port != 0 || raw.SocksPort != 0 || raw.RedirPort != 0 || raw.TProxyPort != 0 ||
		len(raw.Listeners) != 0 || len(raw.Tunnels) != 0 || raw.ShadowSocksConfig != "" || raw.VmessConfig != "" ||
		raw.TuicServer.Enable || raw.DNS.Listen != "" || len(raw.Authentication) != 0 || len(raw.SkipAuthPrefixes) != 0 {
		return false
	}
	if raw.NTP.Enable || raw.Interface != "" || raw.RoutingMark != 0 || raw.ExternalController != "" ||
		raw.ExternalControllerPipe != "" || raw.ExternalControllerUnix != "" || raw.ExternalControllerTLS != "" ||
		raw.ExternalControllerRoutingMark != 0 || raw.ExternalDohServer != "" || raw.Secret != "" ||
		!reflect.DeepEqual(raw.ExternalControllerCors, defaults.ExternalControllerCors) || !reflect.DeepEqual(raw.TLS, defaults.TLS) {
		return false
	}
	if raw.GeoAutoUpdate || raw.GeoXUrl != defaults.GeoXUrl || raw.ExternalUIURL != "" && raw.ExternalUIURL != defaults.ExternalUIURL {
		return false
	}
	return true
}

func (s *WebProfiles) validSubscriptionRuntime(raw *config.RawConfig) bool {
	defaults := config.DefaultRawConfig()
	if !validSubscriptionHost(raw, defaults) {
		return false
	}
	// The Web client generates either an enable-only TUN block or its mixed
	// template. A later user PATCH can flip enable on either representation.
	tun := defaults.Tun
	tun.Enable = raw.Tun.Enable
	if raw.Tun.Stack == C.TunMixed {
		tun.Stack = C.TunMixed
		tun.DNSHijack = []string{"any:53"}
	}
	if !reflect.DeepEqual(raw.Tun, tun) {
		return false
	}
	return validSubscriptionProviders(raw, s.validProviderSource)
}

func validSubscriptionProviders(raw *config.RawConfig, validSource func(providerSource) bool) bool {
	for _, providers := range []map[string]map[string]any{raw.ProxyProvider, raw.RuleProvider} {
		for _, provider := range providers {
			source, ok := readProviderSource(provider)
			// The client strips HTTP cache paths before submission. Let Mihomo
			// validate the contents of inline payloads during construction.
			if !ok || (source.kind == "http" && source.path != "") ||
				(source.kind != "inline" && !validSource(source)) {
				return false
			}
		}
	}
	return true
}

func namedEntry(item any) bool {
	row, ok := item.(map[string]any)
	return ok && strings.TrimSpace(asText(row["name"])) != "" && strings.TrimSpace(asText(row["type"])) != ""
}

func validRule(rule string) bool {
	kind, rest, ok := strings.Cut(rule, ",")
	if !ok || strings.TrimSpace(kind) == "" {
		return false
	}
	arg, target, _ := strings.Cut(rest, ",")
	return strings.TrimSpace(arg) != "" && (strings.EqualFold(strings.TrimSpace(kind), "MATCH") || strings.TrimSpace(target) != "")
}

func (s *WebProfiles) validProvider(node map[string]any, rules bool) bool {
	source, ok := readProviderSource(node)
	if !ok {
		return false
	}
	if source.kind == "inline" {
		items, _ := node["payload"].([]any)
		for _, item := range items {
			if rules && strings.TrimSpace(asText(item)) == "" || !rules && !namedEntry(item) {
				return false
			}
		}
		return len(items) > 0
	}
	return s.validProviderSource(source)
}

func (s *WebProfiles) validProviderSource(source providerSource) bool {
	switch source.kind {
	case "file":
		return strings.TrimSpace(source.path) != "" && safeProviderPath(s.home, source.path)
	case "http":
		return s.validURL(source.url, true)
	default:
		return false
	}
}
