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
