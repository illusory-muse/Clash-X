package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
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

func TestPrivateBoundedCoreLog(t *testing.T) {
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
	if info, err := file.Stat(); err != nil || info.Mode().Perm() != 0600 || info.Size() != 6 {
		t.Fatal("incorrect rotation or permissions")
	}
	if data, err := os.ReadFile(old); err != nil || string(data) != "keep" {
		t.Fatal("modified unrelated hard link")
	}
	if _, err := readCredential(old); err == nil {
		t.Fatal("accepted world readable credential")
	}
}
