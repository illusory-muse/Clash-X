package main

import (
	"bytes"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/sirupsen/logrus"
)

func TestLogFileRejectsSymlink(t *testing.T) {
	dir := t.TempDir()
	victim := filepath.Join(dir, "victim")
	if err := os.WriteFile(victim, []byte("keep"), 0o644); err != nil {
		t.Fatal(err)
	}
	logPath := filepath.Join(dir, "core.log")
	if err := os.Symlink(victim, logPath); err != nil {
		t.Skipf("symlink unavailable: %v", err)
	}
	if file := setupLogFile(logPath); file != nil {
		_ = file.Close()
		t.Fatal("opened a symlinked log file")
	}
	if data, err := os.ReadFile(victim); err != nil || !bytes.Equal(data, []byte("keep")) {
		t.Fatalf("victim changed: %q, %v", data, err)
	}
}

func TestControllerTicketFile(t *testing.T) {
	dir := t.TempDir()
	name := filepath.Join(dir, "ticket")
	for _, sample := range []string{"", "test value", strings.Repeat("a", 513), strings.Repeat("b", 512)} {
		if err := os.WriteFile(name, []byte(sample), 0o600); err != nil {
			t.Fatal(err)
		}
		got, err := readCredential(name)
		if (err == nil) != (len(sample) == 512) || err == nil && got != sample {
			t.Errorf("unexpected result for ticket of length %d", len(sample))
		}
	}
	link := filepath.Join(dir, "link")
	if err := os.Symlink(name, link); err == nil {
		if _, err := readCredential(link); err == nil {
			t.Fatal("accepted symlinked credential")
		}
	}
}

func TestPrivateBoundedCoreLog(t *testing.T) {
	defer logrus.SetOutput(logrus.StandardLogger().Out)
	dir := t.TempDir()
	old := filepath.Join(dir, "old")
	name := filepath.Join(dir, "core.log")
	if err := os.WriteFile(old, []byte("keep"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.Link(old, name); err != nil {
		t.Skip("links unavailable")
	}
	file := setupLogFile(name)
	if file == nil {
		t.Fatal("no log file")
	}
	defer file.Close()
	out := limitedLog{file: file}
	if _, err := out.Write(make([]byte, maxLogBytes)); err != nil {
		t.Fatal(err)
	}
	if _, err := out.Write([]byte("latest")); err != nil {
		t.Fatal(err)
	}
	opened, statErr := file.Stat()
	if statErr != nil || runtime.GOOS != "windows" && opened.Mode().Perm() != 0600 || opened.Size() != 6 {
		t.Fatal("incorrect rotation or permissions")
	}
	published, err := os.Stat(name)
	if err != nil || !os.SameFile(published, opened) {
		t.Fatal("log writer is not the published file")
	}
	if data, err := os.ReadFile(old); err != nil || string(data) != "keep" {
		t.Fatal("modified unrelated hard link")
	}
	if _, err := readCredential(old); runtime.GOOS != "windows" && err == nil {
		t.Fatal("accepted world readable credential")
	}
}
