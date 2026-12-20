package main

import (
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"clashx/core/internal/cxcore"

	"github.com/metacubex/mihomo/constant"
	"github.com/sirupsen/logrus"
)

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
	file, err := root.OpenFile(name, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o644)
	if err != nil {
		fmt.Fprintf(os.Stderr, "LOG_WARN: cannot open log file: %v\n", err)
		return nil
	}
	logrus.StandardLogger().SetOutput(io.MultiWriter(os.Stdout, file))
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
	secret := flag.String("secret", "", "external controller secret")
	parentPID := flag.Int("parent-pid", 0, "exit when this process disappears")
	seedHome := flag.String("seed-home", "", "copy missing cache/geodata files from this home directory")
	logFile := flag.String("log-file", "", "write logs to this file (in addition to stdout)")
	flag.Parse()

	if *home == "" || *configPath == "" {
		fmt.Fprintln(os.Stderr, "usage: clashx-core --home <dir> --config <file> --controller <addr> --secret <secret>")
		os.Exit(64)
	}
	if strings.TrimSpace(*secret) == "" {
		fmt.Fprintln(os.Stderr, "INIT_ERROR: --secret must not be empty")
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
	if err := os.MkdirAll(absHome, 0o755); err != nil {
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

	if err := cxcore.Start(raw, *controller, *secret); err != nil {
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
