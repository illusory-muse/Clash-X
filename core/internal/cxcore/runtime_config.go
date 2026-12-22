package cxcore

import (
	"bytes"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"go.yaml.in/yaml/v3"
)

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
	return raw, nil
}

func parseRuntime(payload []byte) (*config.Config, error) {
	raw, err := decodeRuntime(payload)
	if err != nil {
		return nil, err
	}
	if err := validateRuntime(raw, C.Path.HomeDir()); err != nil {
		return nil, err
	}
	return config.ParseRawConfig(raw)
}

func validateRuntime(raw *config.RawConfig, home string) error {
	if raw.IPTables.Enable || raw.Tun.FileDescriptor != 0 || raw.NTP.WriteToSystem || raw.ExternalUI != "" {
		return errInvalidProfiles
	}
	for _, inbound := range raw.Listeners {
		for key, value := range inbound {
			if strings.EqualFold(key, "file-descriptor") || (strings.EqualFold(key, "type") && strings.EqualFold(asText(value), "tun")) {
				return errInvalidProfiles
			}
		}
	}
	for _, providers := range []map[string]map[string]any{raw.ProxyProvider, raw.RuleProvider} {
		for _, provider := range providers {
			for key, value := range provider {
				if strings.EqualFold(key, "path") {
					if name, ok := value.(string); !ok || !safeProviderPath(home, name) {
						return errInvalidProfiles
					}
				}
			}
		}
	}
	return nil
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
	if !filepath.IsLocal(name) || name == "." {
		return false
	}
	for name != "." {
		lower := strings.ToLower(name)
		if strings.HasPrefix(lower, ".runtime") && strings.HasSuffix(lower, ".tmp") {
			return false
		}
		switch lower {
		case ProfilesFile, "config.yaml", "active.yaml", "runtime.yaml", "runtime-local.yaml", "core.log", "cache.db":
			return false
		}
		info, err := os.Lstat(filepath.Join(home, name))
		if (err == nil && info.Mode()&os.ModeSymlink != 0) || (err != nil && !os.IsNotExist(err)) {
			return false
		}
		name = filepath.Dir(name)
	}
	return true
}
