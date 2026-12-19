package cxcore

import (
	_ "embed"
	"io"
	"os"
	"path/filepath"
	"strings"
)

//go:embed geodata/GeoSite.dat
var embeddedGeoSite []byte

//go:embed geodata/geoip.metadb
var embeddedGeoIP []byte

// EnsureGeodata seeds the Mihomo home directory with the bundled rule
// databases. Without this, the first start (and every elevated TUN start with
// a fresh home) blocks on downloading GeoSite.dat/geoip.metadb from GitHub.
func EnsureGeodata(homeDir string) error {
	if homeDir == "" {
		return nil
	}
	if err := os.MkdirAll(homeDir, 0o755); err != nil {
		return err
	}
	if err := writeIfMissing(filepath.Join(homeDir, "GeoSite.dat"), embeddedGeoSite); err != nil {
		return err
	}
	return writeIfMissing(filepath.Join(homeDir, "geoip.metadb"), embeddedGeoIP)
}

func writeIfMissing(path string, data []byte) error {
	if info, err := os.Stat(path); err == nil && info.Size() > 0 {
		return nil
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// SeedHome copies existing cache / provider / geodata files from source into
// target when they are missing. It is used by elevated helper processes so TUN
// mode does not re-download providers or rule databases into a fresh home.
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
	if err := os.MkdirAll(absTarget, 0o755); err != nil {
		return err
	}
	return copyMissing(absSource, absTarget, 0)
}

func copyMissing(srcDir, dstDir string, depth int) error {
	if depth > 3 {
		return nil
	}
	entries, err := os.ReadDir(srcDir)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		name := entry.Name()
		if entry.IsDir() {
			if err := copyMissing(filepath.Join(srcDir, name), filepath.Join(dstDir, name), depth+1); err != nil {
				continue
			}
			continue
		}
		if !entry.Type().IsRegular() {
			continue
		}
		lower := strings.ToLower(name)
		if lower == "runtime.yaml" || lower == "core.log" || strings.HasSuffix(lower, ".tmp") {
			continue
		}
		dstPath := filepath.Join(dstDir, name)
		if info, statErr := os.Stat(dstPath); statErr == nil && info.Size() > 0 {
			continue
		}
		if err := copyFile(filepath.Join(srcDir, name), dstPath); err != nil {
			continue
		}
	}
	return nil
}

func copyFile(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		return err
	}
	tmp := dst + ".tmp"
	out, err := os.OpenFile(tmp, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o644)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		_ = out.Close()
		_ = os.Remove(tmp)
		return err
	}
	if err := out.Close(); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return os.Rename(tmp, dst)
}
