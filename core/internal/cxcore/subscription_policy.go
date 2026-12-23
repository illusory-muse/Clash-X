package cxcore

import (
	"reflect"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"

	"clashx/core/internal/policy"
)

func (s *WebProfiles) subscriptionPolicy() policy.Subscription {
	return policy.Subscription{
		AllowURL:  s.validURL,
		AllowFile: func(name string) bool { return safeProviderPath(s.home, name) },
	}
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
	return s.subscriptionPolicy().ValidRuntimeProviders(raw.ProxyProvider, raw.RuleProvider)
}
