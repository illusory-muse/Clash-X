package cxcore

import (
	"os"
	"path/filepath"

	adapterprovider "github.com/metacubex/mihomo/adapter/provider"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	P "github.com/metacubex/mihomo/constant/provider"
	ruleprovider "github.com/metacubex/mihomo/rules/provider"
)

// A provider URL change moves Mihomo's default cache file to a new URL hash.
// Copy the previous cache first so ApplyConfig can start from it instead of
// blocking on a synchronous download; the returned providers are refreshed
// from their new URL after the configuration is accepted.
func migrateProviderCaches(previous, next *config.Config) []P.Provider {
	var refresh []P.Provider
	for name, nextProvider := range next.Providers {
		if previousProvider, ok := previous.Providers[name]; ok &&
			prepareProviderCache(previousProvider, nextProvider) {
			refresh = append(refresh, nextProvider)
		}
	}
	for name, nextProvider := range next.RuleProviders {
		if previousProvider, ok := previous.RuleProviders[name]; ok &&
			prepareProviderCache(previousProvider, nextProvider) {
			refresh = append(refresh, nextProvider)
		}
	}
	return refresh
}

func refreshMigratedProviders(providers []P.Provider) {
	for _, provider := range providers {
		go func(provider P.Provider) {
			_ = provider.Update()
		}(provider)
	}
}

func prepareProviderCache(previous, next P.Provider) bool {
	if previous.VehicleType() != P.HTTP || next.VehicleType() != P.HTTP {
		return false
	}
	oldPath := providerCachePath(previous)
	newPath := providerCachePath(next)
	home := C.Path.HomeDir()
	if oldPath == "" || newPath == "" || oldPath == newPath {
		return false
	}
	if !safeProviderPath(home, oldPath) || !safeProviderPath(home, newPath) {
		return false
	}
	if _, err := os.Stat(newPath); err == nil {
		return false
	}
	info, err := os.Stat(oldPath)
	if err != nil || !info.Mode().IsRegular() {
		return false
	}
	buf, err := os.ReadFile(oldPath)
	if err != nil {
		return false
	}
	return writeProviderCache(newPath, buf) == nil
}

func writeProviderCache(path string, buf []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	return os.WriteFile(path, buf, 0o600)
}

func providerCachePath(provider P.Provider) string {
	switch p := provider.(type) {
	case *adapterprovider.ProxySetProvider:
		return p.Vehicle().Path()
	case *ruleprovider.RuleSetProvider:
		return p.Vehicle().Path()
	default:
		return ""
	}
}
