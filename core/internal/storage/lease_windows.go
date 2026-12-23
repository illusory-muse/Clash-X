package storage

import (
	"io"
	"os"

	"golang.org/x/sys/windows"
)

// Windows cannot lock a directory with LockFileEx. Keep the reserved control
// file across launches so concurrent owners always contend on the same file.
func AcquireWriter(home string) (io.Closer, error) {
	root, err := OpenExistingRoot(home)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	const name = ".control-writer.lock"
	if info, err := root.Lstat(name); err == nil && !info.Mode().IsRegular() {
		return nil, os.ErrInvalid
	} else if err != nil && !os.IsNotExist(err) {
		return nil, err
	}
	f, err := root.OpenFile(name, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	flags := uint32(windows.LOCKFILE_EXCLUSIVE_LOCK | windows.LOCKFILE_FAIL_IMMEDIATELY)
	if err := windows.LockFileEx(windows.Handle(f.Fd()), flags, 0, 1, 0, &windows.Overlapped{}); err != nil {
		f.Close()
		return nil, &os.PathError{Op: "lock", Path: home, Err: err}
	}
	return f, nil
}
