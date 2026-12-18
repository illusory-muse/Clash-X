package main

import (
	"flag"
	"fmt"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"

	"clashx/core/internal/cxcore"

	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub"
)

func main() {
	if len(os.Args) > 1 && os.Args[1] == "web" {
		os.Exit(runWeb(os.Args[2:]))
	}
	home := flag.String("home", "", "mihomo home directory")
	configPath := flag.String("config", "", "runtime configuration file")
	controller := flag.String("controller", "127.0.0.1:9090", "external controller listen address")
	secret := flag.String("secret", "", "external controller secret")
	parentPID := flag.Int("parent-pid", 0, "exit when this process disappears")
	flag.Parse()

	if *home == "" || *configPath == "" {
		fmt.Fprintln(os.Stderr, "usage: clashx-core --home <dir> --config <file> --controller <addr> --secret <secret>")
		os.Exit(64)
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

	constant.SetHomeDir(absHome)
	constant.SetConfig(absConfig)
	cxcore.RegisterRoutes()

	if *parentPID > 0 {
		go watchParent(*parentPID)
	}

	raw, err := os.ReadFile(absConfig)
	if err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: cannot read config: %v\n", err)
		os.Exit(2)
	}

	if err := hub.Parse(
		raw,
		hub.WithExternalController(*controller),
		hub.WithSecret(*secret),
	); err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: %v\n", err)
		os.Exit(2)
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
