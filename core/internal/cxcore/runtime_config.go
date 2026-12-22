package cxcore

import (
	"bytes"
	"errors"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"go.yaml.in/yaml/v3"
)

// ReadRuntimeFile applies the controller's size limit before parsing startup YAML.
func ReadRuntimeFile(name string) ([]byte, error) {
	return readStartupFile(name, maxControllerBody, false)
}

// ReadControllerTicket reads the desktop launcher's private credential file.
func ReadControllerTicket(name string) ([]byte, error) {
	return readStartupFile(name, 512, true)
}

func readStartupFile(name string, limit int64, private bool) ([]byte, error) {
	root, err := os.OpenRoot(filepath.Dir(name))
	if err != nil {
		return nil, err
	}
	defer root.Close()
	base := filepath.Base(name)
	info, err := root.Lstat(base)
	if err != nil {
		return nil, err
	}
	return readRegularFile(root, base, info, limit, private)
}

func readRegularFile(root *os.Root, name string, info os.FileInfo, limit int64, private bool) ([]byte, error) {
	valid := func(fi os.FileInfo) bool {
		return fi.Mode().IsRegular() && fi.Size() <= limit && (!private || runtime.GOOS == "windows" || fi.Mode().Perm()&0o077 == 0)
	}
	if !valid(info) {
		return nil, errors.New("invalid startup file")
	}
	// A replacement FIFO must not stall startup. Check the opened object, not
	// just its old directory entry, before reading any bytes.
	f, err := root.OpenFile(name, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	opened, err := f.Stat()
	if err != nil || !valid(opened) || !os.SameFile(info, opened) {
		return nil, errors.New("invalid or replaced startup file")
	}
	data, err := io.ReadAll(io.LimitReader(f, limit+1))
	if int64(len(data)) > limit {
		return nil, errProfilesTooLarge
	}
	return data, err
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

type providerSource struct {
	kind, path, url string
}

// Match Mihomo's case folding, but never let two spellings compete for a field.
func readProviderSource(node map[string]any) (providerSource, bool) {
	var source providerSource
	var hasType, hasPath, hasURL, nullURL bool
	for key, value := range node {
		text, ok := value.(string)
		switch {
		case strings.EqualFold(key, "type"):
			if !ok || hasType {
				return providerSource{}, false
			}
			source.kind, hasType = text, true
		case strings.EqualFold(key, "path"):
			if !ok || hasPath {
				return providerSource{}, false
			}
			source.path, hasPath = text, true
		case strings.EqualFold(key, "url"):
			if hasURL || (!ok && value != nil) {
				return providerSource{}, false
			}
			source.url, hasURL, nullURL = text, true, value == nil
		}
	}
	// Mihomo ignores a single null URL on non-HTTP sources. It still counts
	// as a field for duplicate detection, regardless of map iteration order.
	return source, !nullURL || source.kind == "inline" || source.kind == "file"
}

func validProviderPaths(home, dir string, providers map[string]map[string]any) bool {
	for _, provider := range providers {
		source, ok := readProviderSource(provider)
		if !ok {
			return false
		}
		name := source.path
		if source.kind == "http" && name == "" {
			name = C.Path.GetPathByHash(dir, source.url)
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
