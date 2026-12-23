package storage

import (
	"errors"
	"io"
	"io/fs"
	"os"
	"strings"
	"testing"
	"testing/iotest"
)

func testRoot(t *testing.T) *os.Root {
	t.Helper()
	root, err := OpenExistingRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { root.Close() })
	return root
}

func TestStageDoesNotReplaceUntilPublished(t *testing.T) {
	root := testRoot(t)
	if err := root.WriteFile("profiles.json", []byte("old"), 0o600); err != nil {
		t.Fatal(err)
	}
	check := func(want string) {
		t.Helper()
		if got, err := root.ReadFile("profiles.json"); err != nil || string(got) != want {
			t.Fatalf("expected %q, got %q: %v", want, got, err)
		}
	}
	for _, publish := range []bool{false, true} {
		stage, err := Stage(root, "profiles.json", strings.NewReader("next"), 0o600)
		if err != nil {
			t.Fatal(err)
		}
		check("old")
		if publish {
			if err := stage.Publish(); err != nil {
				t.Fatal(err)
			}
		}
		stage.Discard()
		if err := stage.Publish(); !errors.Is(err, fs.ErrClosed) {
			t.Fatalf("published a consumed candidate: %v", err)
		}
	}
	check("next")
	if files, err := fs.ReadDir(root.FS(), "."); err != nil || len(files) != 1 {
		t.Fatalf("temporary files leaked: %v %v", files, err)
	}
}

func TestStageCleansUpAfterPartialWriteAndFailedRename(t *testing.T) {
	root := testRoot(t)
	broken := io.MultiReader(strings.NewReader("partial"), iotest.ErrReader(io.ErrUnexpectedEOF))
	if err := WriteAtomic(root, "profiles.json", broken, 0o600); !errors.Is(err, io.ErrUnexpectedEOF) {
		t.Fatalf("unexpected write error: %v", err)
	}
	if files, err := fs.ReadDir(root.FS(), "."); err != nil || len(files) != 0 {
		t.Fatalf("partial data survived: %v %v", files, err)
	}
	staged, err := Stage(root, "profiles.json", strings.NewReader("candidate"), 0o600)
	if err != nil {
		t.Fatal(err)
	}
	if err := root.Mkdir("profiles.json", 0o700); err != nil {
		t.Fatal(err)
	}
	if err := staged.publish(func(*os.Root, string) error {
		t.Fatal("sync called after failed rename")
		return nil
	}); err == nil {
		t.Fatal("rename unexpectedly replaced a directory")
	}
	staged.Discard()
	if _, err := Stage(root, "profiles.json", strings.NewReader("candidate"), 0o600); err == nil {
		t.Fatal("non-regular destination accepted during staging")
	}
	if files, err := fs.ReadDir(root.FS(), "."); err != nil || len(files) != 1 || !files[0].IsDir() {
		t.Fatalf("failed rename leaked or replaced files: %v %v", files, err)
	}
}

func TestDirectorySyncFailureKeepsPublishedFile(t *testing.T) {
	root := testRoot(t)
	if err := root.Mkdir("nested", 0700); err != nil {
		t.Fatal(err)
	}
	const name = "nested/profiles.json"
	if err := root.WriteFile(name, []byte("old"), 0600); err != nil {
		t.Fatal(err)
	}
	stage, err := Stage(root, name, strings.NewReader("next"), 0600)
	if err != nil {
		t.Fatal(err)
	}
	defer stage.Discard()
	called := false
	err = stage.publish(func(r *os.Root, dir string) error {
		called = true
		if r != root || dir != "nested" {
			t.Fatalf("wrong parent directory: %s", dir)
		}
		if got, err := r.ReadFile(name); err != nil || string(got) != "next" {
			t.Fatalf("sync before rename: %q %v", got, err)
		}
		return io.ErrUnexpectedEOF
	})
	if err != nil || !called {
		t.Fatalf("published write reported as failed or skipped sync: %v", err)
	}
	if err := stage.Publish(); !errors.Is(err, fs.ErrClosed) {
		t.Fatalf("published candidate was still writable: %v", err)
	}
}

func TestWriterLeaseSurvivesCatalogReplacement(t *testing.T) {
	home := t.TempDir()
	owner, err := AcquireWriter(home)
	if err != nil {
		t.Fatal(err)
	}
	root, err := OpenExistingRoot(home)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	for _, content := range []string{"first", "second"} {
		if err := WriteAtomic(root, "profiles.json", strings.NewReader(content), 0600); err != nil {
			t.Fatal(err)
		}
		if other, err := AcquireWriter(home); err == nil {
			other.Close()
			t.Fatal("second owner opened the same directory")
		}
	}
	if err := owner.Close(); err != nil {
		t.Fatal(err)
	}
	next, err := AcquireWriter(home)
	if err != nil {
		t.Fatal(err)
	}
	next.Close()
}
