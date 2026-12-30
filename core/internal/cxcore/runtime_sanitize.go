package cxcore

import (
	"sort"
	"strings"

	"github.com/metacubex/mihomo/config"

	"clashx/core/internal/policy"
)

// Profile/subscription YAML is untrusted input. Keep proxy behavior, but never
// let it open control surfaces/listeners or change host-level privileges.
func sanitizeRuntime(raw *config.RawConfig, home string) {
	defaults := config.DefaultRawConfig()
	raw.AllowLan = false
	raw.BindAddress = defaults.BindAddress
	raw.Port = 0
	raw.SocksPort = 0
	raw.RedirPort = 0
	raw.TProxyPort = 0
	raw.ShadowSocksConfig = ""
	raw.VmessConfig = ""
	raw.Authentication = defaults.Authentication
	raw.SkipAuthPrefixes = defaults.SkipAuthPrefixes
	raw.LanAllowedIPs = defaults.LanAllowedIPs
	raw.LanDisAllowedIPs = defaults.LanDisAllowedIPs
	raw.Listeners = nil
	raw.Tunnels = nil
	raw.TuicServer = defaults.TuicServer
	raw.DNS.Listen = ""
	raw.DNS.ListenRoutingMark = 0
	raw.TLS = defaults.TLS
	raw.IPTables = defaults.IPTables
	raw.NTP = defaults.NTP
	raw.ExternalController = ""
	raw.ExternalControllerTLS = ""
	raw.ExternalControllerUnix = ""
	raw.ExternalControllerPipe = ""
	raw.ExternalControllerRoutingMark = 0
	raw.ExternalControllerCors = defaults.ExternalControllerCors
	raw.ExternalUI = ""
	raw.ExternalUIName = ""
	raw.ExternalUIURL = ""
	raw.ExternalDohServer = ""
	raw.Secret = ""
	raw.Tun.FileDescriptor = 0
	sanitizeProviders(raw.ProxyProvider, home)
	sanitizeProviders(raw.RuleProvider, home)
	raw.ProxyGroup = sanitizeGroupFallbacks(raw.ProxyGroup)
}

func sanitizeProviders(providers map[string]map[string]any, home string) {
	for name, provider := range providers {
		source, ok := policy.ParseProviderSource(provider)
		if !ok {
			delete(providers, name)
			continue
		}
		if source.Kind != "file" {
			for key := range provider {
				if strings.EqualFold(key, "path") {
					delete(provider, key)
				}
			}
			continue
		}
		if !safeProviderPath(home, source.Path) {
			delete(providers, name)
		}
	}
}

func sanitizeGroupFallbacks(groups []map[string]any) []map[string]any {
	out := make([]map[string]any, 0, len(groups))
	for _, group := range groups {
		if group == nil {
			continue
		}
		var keys []string
		for key := range group {
			if strings.EqualFold(key, "empty-fallback") {
				keys = append(keys, key)
			}
		}
		if len(keys) > 1 {
			sort.Strings(keys)
			keep := keys[0]
			for _, key := range keys {
				if key == "empty-fallback" {
					keep = key
				}
			}
			for _, key := range keys {
				if key != keep {
					delete(group, key)
				}
			}
		}
		out = append(out, group)
	}
	return out
}
