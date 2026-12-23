//go:build !windows

package storage

import (
	"io"
	"os"

	"golang.org/x/sys/unix"
)

// AcquireWriter locks the directory itself. Renaming a staged catalog over the
// current file cannot detach the lock. The OS releases it on process death.
func AcquireWriter(home string) (io.Closer, error) {
	root, err := OpenExistingRoot(home)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	dir, err := root.Open(".")
	if err != nil {
		return nil, err
	}
	if err := unix.Flock(int(dir.Fd()), unix.LOCK_EX|unix.LOCK_NB); err != nil {
		dir.Close()
		return nil, &os.PathError{Op: "lock", Path: home, Err: err}
	}
	return dir, nil
}
