package cxcore

import (
	"bytes"
	_ "embed"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strings"

	"clashx/core/internal/storage"
)

//go:embed geodata/GeoSite.dat
var embeddedGeoSite []byte

//go:embed geodata/geoip.metadb
var embeddedGeoIP []byte

func openDataRoot(dir string) (*os.Root, error) {
	if dir == "" {
		return nil, errors.New("empty data directory")
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	return storage.OpenExistingRoot(dir)
}

func writeRootIfMissing(root *os.Root, name string, data []byte) error {
	native := filepath.FromSlash(name)
	info, err := root.Lstat(native)
	if err == nil {
		if info.Mode()&os.ModeSymlink != 0 || !info.Mode().IsRegular() {
			return fmt.Errorf("拒绝写入非普通文件: %s", name)
		}
		if info.Size() > 0 {
			return nil
		}
	} else if !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return storage.WriteAtomic(root, name, bytes.NewReader(data), 0o644)
}

// Seeds bundled GeoSite.dat/geoip.metadb so fresh and elevated TUN starts do
// not block on downloads; access stays confined to homeDir.
func EnsureGeodata(homeDir string) error {
	if homeDir == "" {
		return nil
	}
	root, err := openDataRoot(homeDir)
	if err != nil {
		return err
	}
	defer root.Close()
	if err := writeRootIfMissing(root, "GeoSite.dat", embeddedGeoSite); err != nil {
		return err
	}
	return writeRootIfMissing(root, "geoip.metadb", embeddedGeoIP)
}

// Copies missing cache/provider/geodata files for elevated TUN helpers.
func SeedHome(target, source string) error {
	absTarget, err := filepath.Abs(target)
	if err != nil {
		return err
	}
	absSource, err := filepath.Abs(source)
	if err != nil {
		return err
	}
	if absTarget == absSource {
		return nil
	}
	src, err := storage.OpenExistingRoot(absSource)
	if err != nil {
		return err
	}
	defer src.Close()
	dst, err := openDataRoot(absTarget)
	if err != nil {
		return err
	}
	defer dst.Close()
	return copyMissing(src, dst, ".", 0)
}

func ensureRootDir(root *os.Root, rel string) error {
	if rel == "" || rel == "." {
		return nil
	}
	native := filepath.FromSlash(rel)
	info, err := root.Lstat(native)
	if err == nil {
		if info.Mode()&os.ModeSymlink != 0 || !info.IsDir() {
			return fmt.Errorf("拒绝进入非普通目录: %s", rel)
		}
		return nil
	}
	if !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return root.Mkdir(native, 0o700)
}

func copyMissing(src, dst *os.Root, rel string, depth int) error {
	if depth > 3 {
		return nil
	}
	entries, err := fs.ReadDir(src.FS(), rel)
	if err != nil {
		return err
	}
	var firstErr error
	keep := func(err error) {
		if err != nil && firstErr == nil {
			firstErr = err
		}
	}
	for _, entry := range entries {
		name := entry.Name()
		child := name
		if rel != "." {
			child = path.Join(rel, name)
		}
		if entry.Type()&os.ModeSymlink != 0 {
			continue
		}
		lower := strings.ToLower(name)
		if depth == 0 {
			if entry.IsDir() {
				switch lower {
				case "proxy_providers", "rule_providers", "providers", "rules", "proxies":
				default:
					continue
				}
			} else {
				switch lower {
				case "geoip.metadb", "geoip.dat", "geosite.dat", "country.mmdb", "asn.mmdb", "cache.db", "cache.dat":
				default:
					continue
				}
			}
		}
		if entry.IsDir() {
			if err := ensureRootDir(dst, child); err != nil {
				// An existing symlink or non-directory destination is skipped
				// as a security boundary; real create failures are reported.
				if info, statErr := dst.Lstat(filepath.FromSlash(child)); statErr == nil &&
					(info.Mode()&os.ModeSymlink != 0 || !info.IsDir()) {
					continue
				}
				keep(err)
				continue
			}
			keep(copyMissing(src, dst, child, depth+1))
			continue
		}
		if !entry.Type().IsRegular() {
			continue
		}
		if lower == "runtime.yaml" || lower == "active.yaml" || lower == "profiles.json" || lower == "config.yaml" || lower == "core.log" || strings.HasSuffix(lower, ".tmp") {
			continue
		}
		if info, statErr := dst.Lstat(filepath.FromSlash(child)); statErr == nil {
			if info.Mode()&os.ModeSymlink != 0 || !info.Mode().IsRegular() || info.Size() > 0 {
				continue
			}
		}
		in, err := src.Open(filepath.FromSlash(child))
		if err != nil {
			keep(err)
			continue
		}
		info, statErr := in.Stat()
		if statErr != nil {
			_ = in.Close()
			keep(statErr)
			continue
		}
		if !info.Mode().IsRegular() {
			_ = in.Close()
			continue
		}
		// A source file could be replaced between ReadDir and Open; Root keeps
		// both the source and destination inside their respective directories.
		copyErr := storage.WriteAtomic(dst, child, in, 0o600)
		_ = in.Close()
		keep(copyErr)
	}
	return firstErr
}
