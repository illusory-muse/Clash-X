package cxcore

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestEnsureGeodataWritesRegularFiles(t *testing.T) {
	dir := t.TempDir()
	if err := EnsureGeodata(dir); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"GeoSite.dat", "geoip.metadb"} {
		data, err := os.ReadFile(filepath.Join(dir, name))
		if err != nil || len(data) == 0 {
			t.Fatalf("%s not seeded: %v", name, err)
		}
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), ".cx-") || strings.HasSuffix(entry.Name(), ".tmp") {
			t.Fatalf("left temporary file %s", entry.Name())
		}
	}
}

func TestGeodataRejectsSymlinkEscapes(t *testing.T) {
	outside := t.TempDir()
	victim := filepath.Join(outside, "victim")
	if err := os.WriteFile(victim, []byte("keep"), 0o644); err != nil {
		t.Fatal(err)
	}
	target := t.TempDir()
	if err := os.Symlink(victim, filepath.Join(target, "GeoSite.dat")); err != nil {
		t.Skipf("symlink unavailable: %v", err)
	}
	if err := EnsureGeodata(target); err == nil {
		t.Fatal("EnsureGeodata accepted a symlinked destination")
	}
	if data, err := os.ReadFile(victim); err != nil || !bytes.Equal(data, []byte("keep")) {
		t.Fatalf("victim changed: %q, %v", data, err)
	}
}

func TestSeedHomeStaysInsideTarget(t *testing.T) {
	source := t.TempDir()
	target := t.TempDir()
	outside := t.TempDir()
	victim := filepath.Join(outside, "victim")
	if err := os.WriteFile(victim, []byte("keep"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(source, "sub"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(source, "sub", "evil"), []byte("payload"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(source, "cache.dat"), []byte("seed-cache"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(source, "cache.dat"), filepath.Join(source, "leak.dat")); err != nil {
		t.Skipf("symlink unavailable: %v", err)
	}
	if err := os.Symlink(outside, filepath.Join(target, "sub")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(victim, filepath.Join(target, "cache.dat")); err != nil {
		t.Fatal(err)
	}
	if err := SeedHome(target, source); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(outside, "evil")); !os.IsNotExist(err) {
		t.Fatalf("symlinked target directory escaped: %v", err)
	}
	if data, err := os.ReadFile(victim); err != nil || !bytes.Equal(data, []byte("keep")) {
		t.Fatalf("symlinked target file changed: %q, %v", data, err)
	}
	if _, err := os.Stat(filepath.Join(target, "leak.dat")); !os.IsNotExist(err) {
		t.Fatalf("source symlink was copied: %v", err)
	}
	data, err := os.ReadFile(filepath.Join(target, "cache.dat"))
	if err != nil || string(data) != "seed-cache" {
		// The target's symlink is skipped; a later regular seed must still work.
		_ = os.Remove(filepath.Join(target, "cache.dat"))
		if err := SeedHome(target, source); err != nil {
			t.Fatal(err)
		}
		data, err = os.ReadFile(filepath.Join(target, "cache.dat"))
		if err != nil || string(data) != "seed-cache" {
			t.Fatalf("regular seed failed: %q, %v", data, err)
		}
	}
}

func TestSeedHomeReportsCopyFailure(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root bypasses directory write permissions")
	}
	source := t.TempDir()
	target := t.TempDir()
	if err := os.WriteFile(filepath.Join(source, "cache.dat"), []byte("seed-cache"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(target, 0o500); err != nil {
		t.Fatal(err)
	}
	defer os.Chmod(target, 0o700)
	if err := SeedHome(target, source); err == nil {
		t.Fatal("SeedHome reported success when the destination was not writable")
	}
}

func TestSeedHomeOnlyCopiesPrivateCaches(t *testing.T) {
	src, dst := t.TempDir(), t.TempDir()
	if err := os.Mkdir(filepath.Join(src, "proxy_providers"), 0700); err != nil {
		t.Fatal(err)
	}
	provider := filepath.Join("proxy_providers", "test.yaml")
	forbidden := []string{"active.yaml", "profiles.json", "config.yaml", "runtime.yaml", "core.log", "provider.yaml", "credential"}
	for _, file := range append(forbidden, provider) {
		if err := os.WriteFile(filepath.Join(src, file), []byte("fixture"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := SeedHome(dst, src); err != nil {
		t.Fatal(err)
	}
	for _, name := range forbidden {
		if _, err := os.Stat(filepath.Join(dst, name)); !os.IsNotExist(err) {
			t.Fatalf("copied %s", name)
		}
	}
	if info, err := os.Stat(filepath.Join(dst, provider)); err != nil || info.Mode().Perm() != 0600 {
		t.Fatal("provider cache not private")
	}
}
