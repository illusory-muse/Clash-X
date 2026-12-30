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

type providerCacheMigration struct {
	refresh []P.Provider
	created []string
}

// A provider URL change moves Mihomo's default cache file to a new URL hash.
// Copy the previous cache first so ApplyConfig can start from it instead of
// blocking on a synchronous download; the returned providers are refreshed
// from their new URL after the configuration is accepted.
func migrateProviderCaches(previous, next *config.Config) providerCacheMigration {
	var migration providerCacheMigration
	add := func(previousProvider, nextProvider P.Provider, ok bool) {
		if !ok {
			return
		}
		if created, ok := prepareProviderCache(previousProvider, nextProvider); ok {
			migration.refresh = append(migration.refresh, nextProvider)
			migration.created = append(migration.created, created)
		}
	}
	for name, nextProvider := range next.Providers {
		previousProvider, ok := previous.Providers[name]
		add(previousProvider, nextProvider, ok)
	}
	for name, nextProvider := range next.RuleProviders {
		previousProvider, ok := previous.RuleProviders[name]
		add(previousProvider, nextProvider, ok)
	}
	return migration
}

func removeProviderCaches(paths []string) {
	for _, path := range paths {
		_ = os.Remove(path)
	}
}

func refreshMigratedProviders(providers []P.Provider) {
	for _, provider := range providers {
		go func(provider P.Provider) {
			_ = provider.Update()
		}(provider)
	}
}

func prepareProviderCache(previous, next P.Provider) (string, bool) {
	if previous.VehicleType() != P.HTTP || next.VehicleType() != P.HTTP {
		return "", false
	}
	oldPath := providerCachePath(previous)
	newPath := providerCachePath(next)
	home := C.Path.HomeDir()
	if oldPath == "" || newPath == "" || oldPath == newPath {
		return "", false
	}
	if !safeProviderPath(home, oldPath) || !safeProviderPath(home, newPath) {
		return "", false
	}
	if _, err := os.Stat(newPath); err == nil {
		return "", false
	}
	info, err := os.Stat(oldPath)
	if err != nil || !info.Mode().IsRegular() {
		return "", false
	}
	buf, err := os.ReadFile(oldPath)
	if err != nil {
		return "", false
	}
	if writeProviderCache(newPath, buf) != nil {
		return "", false
	}
	return newPath, true
}

func writeProviderCache(path string, buf []byte) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".cx-cache-*")
	if err != nil {
		return err
	}
	name := tmp.Name()
	defer func() { _ = os.Remove(name) }()
	if err := tmp.Chmod(0o600); err != nil {
		_ = tmp.Close()
		return err
	}
	if _, err := tmp.Write(buf); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(name, path)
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
