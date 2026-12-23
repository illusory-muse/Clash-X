// Package storage stages data for publication within an existing data root.
package storage

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
)

func OpenExistingRoot(dir string) (*os.Root, error) {
	info, err := os.Lstat(dir)
	if err != nil {
		return nil, err
	}
	if info.Mode()&os.ModeSymlink != 0 || !info.IsDir() {
		return nil, fmt.Errorf("数据目录不是普通目录: %s", dir)
	}
	return os.OpenRoot(dir)
}

func openRootTemp(root *os.Root, dir string, perm fs.FileMode) (string, *os.File, error) {
	dir = filepath.ToSlash(dir)
	for range 8 {
		var nonce [8]byte
		if _, err := rand.Read(nonce[:]); err != nil {
			return "", nil, err
		}
		name := path.Join(dir, ".cx-"+hex.EncodeToString(nonce[:])+".tmp")
		file, err := root.OpenFile(filepath.FromSlash(name), os.O_CREATE|os.O_EXCL|os.O_WRONLY, perm)
		if errors.Is(err, fs.ErrExist) {
			continue
		}
		return name, file, err
	}
	return "", nil, errors.New("cannot allocate a temporary file")
}

// StagedFile belongs to a single writer and borrows its root until cleanup.
type StagedFile struct {
	root      *os.Root
	tmp, name string
}

// Stage writes and syncs a sibling file. The caller must defer Discard,
// including when activation or the final rename fails.
func Stage(root *os.Root, name string, reader io.Reader, perm fs.FileMode) (*StagedFile, error) {
	info, err := root.Lstat(name)
	if err == nil && !info.Mode().IsRegular() {
		return nil, fmt.Errorf("拒绝写入非普通文件: %s", name)
	}
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return nil, err
	}
	name = filepath.ToSlash(name)
	tmp, out, err := openRootTemp(root, path.Dir(name), perm)
	if err != nil {
		return nil, err
	}
	staged := &StagedFile{root, filepath.FromSlash(tmp), filepath.FromSlash(name)}
	if _, err = io.Copy(out, reader); err == nil {
		err = out.Sync()
	}
	if closeErr := out.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		staged.Discard()
		return nil, err
	}
	return staged, nil
}

func (s *StagedFile) Publish() error {
	if s.tmp == "" {
		return fs.ErrClosed
	}
	if err := s.root.Rename(s.tmp, s.name); err != nil {
		return err
	}
	s.tmp = ""
	return nil
}

func (s *StagedFile) Discard() {
	if s.tmp != "" {
		_ = s.root.Remove(s.tmp)
		s.tmp = ""
	}
}

func WriteAtomic(root *os.Root, name string, reader io.Reader, perm fs.FileMode) error {
	staged, err := Stage(root, name, reader, perm)
	if err != nil {
		return err
	}
	defer staged.Discard()
	return staged.Publish()
}
