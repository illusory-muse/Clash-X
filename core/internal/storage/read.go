package storage

import (
	"errors"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"syscall"
)

// ReadStartup opens a configuration or a private controller ticket.
func ReadStartup(name string, limit int64, private bool) ([]byte, error) {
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
	return ReadRegular(root, base, info, limit, private)
}

// ReadRegular opens only the exact regular file inspected by the caller.
func ReadRegular(root *os.Root, name string, info os.FileInfo, limit int64, private bool) ([]byte, error) {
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
		return nil, errors.New("file exceeds size limit")
	}
	return data, err
}
