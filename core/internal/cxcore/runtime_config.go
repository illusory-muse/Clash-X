package cxcore

import (
	"bytes"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"go.yaml.in/yaml/v3"

	"clashx/core/internal/policy"
	"clashx/core/internal/storage"
)

// ReadRuntimeFile applies the controller's size limit before parsing startup YAML.
func ReadRuntimeFile(name string) ([]byte, error) {
	return storage.ReadStartup(name, maxControllerBody, false)
}

// ReadControllerTicket reads the desktop launcher's private credential file.
func ReadControllerTicket(name string) ([]byte, error) {
	return storage.ReadStartup(name, 512, true)
}

func decodeRuntime(payload []byte) (*config.RawConfig, error) {
	if len(payload) > maxControllerBody {
		return nil, errProfilesTooLarge
	}
	var doc yaml.Node
	dec := yaml.NewDecoder(bytes.NewReader(payload))
	if dec.Decode(&doc) != nil || len(doc.Content) != 1 || doc.Content[0].Kind != yaml.MappingNode || len(doc.Content[0].Content) == 0 || dec.Decode(new(yaml.Node)) != io.EOF {
		return nil, errInvalidProfiles
	}
	raw := config.DefaultRawConfig()
	if doc.Decode(raw) != nil {
		return nil, errInvalidProfiles
	}
	for _, group := range raw.ProxyGroup {
		if !policy.NormalizeGroupFallback(group) {
			return nil, errInvalidProfiles
		}
	}
	return raw, nil
}

func parseRuntime(payload []byte) (*config.Config, error) {
	raw, err := decodeRuntime(payload)
	if err != nil {
		return nil, err
	}
	return parseDecodedRuntime(raw)
}

func parseDecodedRuntime(raw *config.RawConfig) (*config.Config, error) {
	if err := validateRuntime(raw, C.Path.HomeDir()); err != nil {
		return nil, err
	}
	return parseWithListeners(raw)
}

func validateRuntime(raw *config.RawConfig, home string) error {
	// Either a path or just a name enables Mihomo's synchronous UI installer.
	// The URL alone is populated even in an untouched DefaultRawConfig.
	if raw.IPTables.Enable || raw.Tun.FileDescriptor != 0 || raw.NTP.WriteToSystem || raw.ExternalUI != "" || raw.ExternalUIName != "" {
		return errInvalidProfiles
	}
	for _, inbound := range raw.Listeners {
		for key, value := range inbound {
			if strings.EqualFold(key, "file-descriptor") || (strings.EqualFold(key, "type") && strings.EqualFold(asText(value), "tun")) {
				return errInvalidProfiles
			}
		}
	}
	if !validProviderPaths(home, "proxies", raw.ProxyProvider) || !validProviderPaths(home, "rules", raw.RuleProvider) {
		return errInvalidProfiles
	}
	return nil
}

func validProviderPaths(home, dir string, providers map[string]map[string]any) bool {
	for _, provider := range providers {
		source, ok := policy.ParseProviderSource(provider)
		if !ok {
			return false
		}
		name := source.Path
		if source.Kind == "http" && name == "" {
			name = C.Path.GetPathByHash(dir, source.URL)
		}
		if !safeProviderPath(home, name) {
			return false
		}
	}
	return true
}

// Mihomo may write provider caches on apply and later on a timer. Never let a
// supplied path become a second writer to the store or escape the data root.
func safeProviderPath(home, name string) bool {
	if name == "" {
		return true
	}
	if filepath.IsAbs(name) {
		if name != filepath.Clean(name) {
			return false // a symlink followed by .. need not resolve lexically
		}
		rel, err := filepath.Rel(home, name)
		if err != nil {
			return false
		}
		name = rel
	}
	name = filepath.Clean(name)
	if !filepath.IsLocal(name) || name == "." || strings.EqualFold(filepath.Join(home, name), C.Path.Config()) {
		return false
	}
	leaf := name
	for name != "." {
		if runtime.GOOS == "windows" && strings.TrimRight(name, " .") != name {
			return false // Win32 may normalize these aliases to a reserved name.
		}
		lower := strings.ToLower(name)
		if strings.HasPrefix(lower, ".control-") || strings.HasPrefix(lower, ".core-log-") ||
			strings.HasSuffix(lower, ".tmp") && (strings.HasPrefix(lower, ".runtime") || strings.HasPrefix(lower, ".cx-")) {
			return false
		}
		switch lower {
		case ProfilesFile, "config.yaml", "active.yaml", "runtime.yaml", "runtime-local.yaml", "runtime-elevated.yaml", "core.log", "cache.db", "cache.dat", ".cache",
			"geosite.dat", "geoip.dat", "geoip.metadb", "geoip.db", "country.mmdb", "asn.mmdb", "bundlemrs.7z":
			return false
		}
		info, err := os.Lstat(filepath.Join(home, name))
		if err == nil {
			if name == leaf && !info.Mode().IsRegular() || name != leaf && !info.IsDir() {
				return false
			}
		} else if !os.IsNotExist(err) {
			return false
		}
		name = filepath.Dir(name)
	}
	return true
}
