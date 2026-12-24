package cxcore

import (
	"strings"

	"clashx/core/internal/policy"
)

func (s *WebProfiles) subscriptionPolicy() policy.Subscription {
	return policy.Subscription{
		AllowURL:  s.validURL,
		AllowFile: func(name string) bool { return safeProviderPath(s.home, name) },
	}
}

// A subscription runtime must not request host privileges: no LAN or extra
// inbound listeners, no controller or system settings of its own. The Web
// client strips these when generating the runtime; this is the host check.
func validSubscriptionHost(cfg *RuntimeConfig) bool {
	if cfg.AllowLan || cfg.Port != 0 || cfg.SocksPort != 0 || cfg.RedirPort != 0 || cfg.TProxyPort != 0 ||
		len(cfg.Listeners) != 0 || len(cfg.Tunnels) != 0 || cfg.ShadowSocksConfig != "" || cfg.VmessConfig != "" ||
		cfg.TuicServer.Enable || cfg.DNS.Listen != "" || len(cfg.Auth) != 0 || len(cfg.SkipAuth) != 0 {
		return false
	}
	if cfg.NTP.Enable || cfg.InterfaceName != "" || cfg.RoutingMark != 0 || cfg.ExternalController != "" ||
		cfg.ExternalControllerPipe != "" || cfg.ExternalControllerUnix != "" || cfg.ExternalControllerTLS != "" ||
		cfg.ExternalControllerRoutingMark != 0 || cfg.ExternalDohServer != "" || cfg.Secret != "" ||
		cfg.CorsPresent || cfg.TLSPresent {
		return false
	}
	if cfg.GeoAutoUpdate || cfg.GeoXURLPresent || cfg.ExternalUIURL != "" {
		return false
	}
	return true
}

func (s *WebProfiles) validSubscriptionRuntime(cfg *RuntimeConfig) bool {
	if !validSubscriptionHost(cfg) {
		return false
	}
	// The Web client generates either an enable-only TUN block or its mixed
	// template. A later user PATCH can flip enable on either representation.
	if cfg.Tun.FileDescriptor != 0 {
		return false
	}
	if cfg.Tun.Stack != "" && !strings.EqualFold(cfg.Tun.Stack, "mixed") {
		return false
	}
	for _, hijack := range cfg.Tun.DNSHijack {
		if hijack != "any:53" {
			return false
		}
	}
	for _, key := range cfg.TunKeys {
		switch key {
		case "enable", "stack", "dns-hijack", "auto-route", "auto-detect-interface":
		default:
			return false
		}
	}
	return s.subscriptionPolicy().ValidRuntimeProviders(cfg.ProxyProvider, cfg.RuleProvider)
}
