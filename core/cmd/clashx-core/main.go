package main

import (
	"crypto/rand"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"time"

	"clashx/core/internal/cxcore"

	"github.com/metacubex/mihomo/constant"
	"github.com/sirupsen/logrus"
)

const maxLogBytes = 4 << 20

type limitedLog struct {
	mu   sync.Mutex
	file *os.File
	used int
}

func (l *limitedLog) Write(data []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	size := len(data)
	if len(data) > maxLogBytes {
		data = data[:maxLogBytes]
	}
	if l.used+len(data) > maxLogBytes {
		if err := l.file.Truncate(0); err != nil {
			return 0, err
		}
		if _, err := l.file.Seek(0, io.SeekStart); err != nil {
			return 0, err
		}
		l.used = 0
	}
	n, err := l.file.Write(data)
	l.used += n
	if err != nil {
		return n, err
	}
	return size, nil
}

func readCredential(name string) (string, error) {
	info, err := os.Lstat(name)
	if err != nil || !info.Mode().IsRegular() || info.Size() > 512 || (runtime.GOOS != "windows" && info.Mode().Perm()&0077 != 0) {
		return "", fmt.Errorf("invalid controller credential file")
	}
	f, err := os.Open(name)
	if err != nil {
		return "", err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, 513))
	token := string(data)
	if err != nil || len(token) == 0 || len(token) > 512 || strings.ContainsAny(token, " \r\n\t") {
		return "", fmt.Errorf("invalid controller credential")
	}
	return token, nil
}

func setupLogFile(path string) *os.File {
	if path == "" {
		return nil
	}
	abs, err := filepath.Abs(path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "LOG_WARN: cannot resolve log file: %v\n", err)
		return nil
	}
	root, err := os.OpenRoot(filepath.Dir(abs))
	if err != nil {
		fmt.Fprintf(os.Stderr, "LOG_WARN: cannot open log directory: %v\n", err)
		return nil
	}
	defer root.Close()
	name := filepath.Base(abs)
	if info, statErr := root.Lstat(name); statErr == nil &&
		(info.Mode()&os.ModeSymlink != 0 || !info.Mode().IsRegular()) {
		fmt.Fprintln(os.Stderr, "LOG_WARN: log path is not a regular file")
		return nil
	}
	// Replace, don't truncate: the old file may also have a hard link.
	temp := ".core-log-" + rand.Text()
	file, err := root.OpenFile(temp, os.O_CREATE|os.O_WRONLY|os.O_EXCL, 0o600)
	if err != nil {
		fmt.Fprintf(os.Stderr, "LOG_WARN: cannot open log file: %v\n", err)
		return nil
	}
	if err := file.Close(); err != nil {
		_ = root.Remove(temp)
		return nil
	}
	if err := root.Rename(temp, name); err != nil {
		_ = root.Remove(temp)
		fmt.Fprintln(os.Stderr, "LOG_WARN: cannot publish log file")
		return nil
	}
	file, err = root.OpenFile(name, os.O_WRONLY, 0)
	if err != nil {
		return nil
	}
	logrus.StandardLogger().SetOutput(io.MultiWriter(os.Stdout, &limitedLog{file: file}))
	return file
}

func failInit(format string, args ...any) {
	message := fmt.Sprintf(format, args...)
	fmt.Fprintf(os.Stderr, "INIT_ERROR: %s\n", message)
	logrus.Errorf("INIT_ERROR: %s", message)
	os.Exit(2)
}

func watchParent(pid int) {
	ticker := time.NewTicker(2 * time.Second)
	defer ticker.Stop()
	for range ticker.C {
		if !processAlive(pid) {
			cxcore.Shutdown()
			return
		}
	}
}

func main() {
	home := flag.String("home", "", "mihomo home directory")
	configPath := flag.String("config", "", "runtime configuration file")
	controller := flag.String("controller", "127.0.0.1:9090", "external controller listen address")
	secretFile := flag.String("secret-file", "", "private controller credential file")
	parentPID := flag.Int("parent-pid", 0, "exit when this process disappears")
	seedHome := flag.String("seed-home", "", "copy missing cache/geodata files from this home directory")
	logFile := flag.String("log-file", "", "write logs to this file (in addition to stdout)")
	flag.Parse()

	if *home == "" || *configPath == "" {
		fmt.Fprintln(os.Stderr, "usage: clashx-core --home <dir> --config <file> --controller <addr> --secret-file <file>")
		os.Exit(64)
	}
	secret, err := readCredential(*secretFile)
	if err != nil {
		fmt.Fprintln(os.Stderr, "INIT_ERROR: 无法读取控制凭据")
		os.Exit(2)
	}
	absHome, err := filepath.Abs(*home)
	if err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: invalid home directory: %v\n", err)
		os.Exit(2)
	}
	absConfig, err := filepath.Abs(*configPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: invalid config path: %v\n", err)
		os.Exit(2)
	}
	if err := os.MkdirAll(absHome, 0o700); err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: cannot create home directory: %v\n", err)
		os.Exit(2)
	}
	if info, err := os.Lstat(absHome); err != nil || info.Mode()&os.ModeSymlink != 0 || !info.IsDir() {
		fmt.Fprintln(os.Stderr, "INIT_ERROR: home directory must be a regular directory")
		os.Exit(2)
	}
	if file := setupLogFile(*logFile); file != nil {
		defer file.Close()
	}

	if *seedHome != "" {
		if err := cxcore.SeedHome(absHome, *seedHome); err != nil {
			logrus.Warnf("[ClashX] seed home failed: %v", err)
		}
	}
	if err := cxcore.EnsureGeodata(absHome); err != nil {
		logrus.Warnf("[ClashX] seed geodata failed: %v", err)
	}

	constant.SetHomeDir(absHome)
	constant.SetConfig(absConfig)

	if *parentPID > 0 {
		go watchParent(*parentPID)
	}

	raw, err := os.ReadFile(absConfig)
	if err != nil {
		failInit("cannot read config: %v", err)
	}

	if err := cxcore.Start(raw, *controller, secret); err != nil {
		failInit("%v", err)
	}

	fmt.Printf("CLASHX_READY controller=%s mihomo=%s\n", *controller, constant.Version)

	sigCh := make(chan os.Signal, 2)
	signal.Notify(sigCh, os.Interrupt, syscall.SIGTERM)
	select {
	case <-sigCh:
		cxcore.Shutdown()
	case <-cxcore.ShutdownChan():
	}
	// Give the HTTP response of /cx/shutdown a moment to flush.
	time.Sleep(100 * time.Millisecond)
	os.Exit(0)
}
