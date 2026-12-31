//go:build !android

package cxcore

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/sirupsen/logrus"

	"clashx/core/internal/storage"
)

// desktopEngine runs concord as a child process. The host may itself be
// elevated for TUN; the child inherits that, as the embedded core did.
type desktopEngine struct {
	home   string
	client *engineClient

	mu   sync.Mutex
	cmd  *exec.Cmd
	done chan error
}

func newDesktopEngine(home string, client *engineClient) *desktopEngine {
	return &desktopEngine{home: home, client: client}
}

// concordBinary finds the concord executable shipped beside the host.
// CLASHX_CONCORD_BIN overrides it for development and smoke tests.
func concordBinary() (string, error) {
	if path := os.Getenv("CLASHX_CONCORD_BIN"); path != "" {
		return path, nil
	}
	name := "concord"
	if runtime.GOOS == "windows" {
		name = "concord.exe"
	}
	exe, err := os.Executable()
	if err != nil {
		return "", err
	}
	candidates := []string{filepath.Join(filepath.Dir(exe), name)}
	if runtime.GOOS == "darwin" {
		candidates = append(candidates, filepath.Join(filepath.Dir(exe), "..", "Resources", name))
	}
	for _, candidate := range candidates {
		if info, err := os.Stat(candidate); err == nil && info.Mode().IsRegular() {
			return candidate, nil
		}
	}
	return "", fmt.Errorf("找不到 concord 内核程序（应在 clashx-core 同目录），请重新安装 Clash-X")
}

func (e *desktopEngine) writeRuntime(cfg *RuntimeConfig) (string, error) {
	payload, err := enginePayload(cfg.Payload, e.home, e.client.addr, e.client.secret)
	if err != nil {
		return "", err
	}
	dir, err := concordHome(e.home)
	if err != nil {
		return "", err
	}
	root, err := storage.OpenExistingRoot(dir)
	if err != nil {
		return "", err
	}
	defer root.Close()
	path := filepath.Join(dir, ".cx-runtime.yaml")
	if err := storage.WriteAtomic(root, ".cx-runtime.yaml", strings.NewReader(string(payload)), 0o600); err != nil {
		return "", err
	}
	return path, nil
}

func (e *desktopEngine) Start(cfg *RuntimeConfig) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.startLocked(cfg)
}

func (e *desktopEngine) startLocked(cfg *RuntimeConfig) error {
	if e.cmd != nil {
		return errors.New("concord 内核已在运行")
	}
	binary, err := concordBinary()
	if err != nil {
		return err
	}
	configPath, err := e.writeRuntime(cfg)
	if err != nil {
		return err
	}
	dir, err := concordHome(e.home)
	if err != nil {
		return err
	}
	cmd := exec.Command(binary, "run", "-c", configPath, "-d", dir)
	cmd.Dir = filepath.Dir(binary)
	tieChildToParent(cmd)
	cmd.Stdout = logrus.StandardLogger().WriterLevel(logrus.InfoLevel)
	cmd.Stderr = logrus.StandardLogger().WriterLevel(logrus.InfoLevel)
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("启动 concord 内核失败: %w", err)
	}
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	e.cmd, e.done = cmd, done
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	ready := make(chan error, 1)
	go func() { ready <- e.client.ready(ctx) }()
	select {
	case err := <-ready:
		if err != nil {
			e.stopLocked()
			return err
		}
		return nil
	case err := <-done:
		e.cmd, e.done = nil, nil
		return fmt.Errorf("concord 内核启动后退出: %v", err)
	}
}

func (e *desktopEngine) running() bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.cmd == nil {
		return false
	}
	select {
	case <-e.done:
		e.cmd, e.done = nil, nil
		return false
	default:
		return true
	}
}

func (e *desktopEngine) Apply(cfg *RuntimeConfig) error {
	if !e.running() {
		// The engine died on its own; a fresh start on the new profile is
		// also the rollback path when verification fails after a crash.
		return e.Start(cfg)
	}
	payload, err := enginePayload(cfg.Payload, e.home, e.client.addr, e.client.secret)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	status, body, err := e.client.request(ctx, http.MethodPut, "/configs", map[string]string{"payload": string(payload)})
	if err != nil {
		if !e.running() {
			return e.Start(cfg)
		}
		return fmt.Errorf("concord 未接受配置: %w", err)
	}
	if status != http.StatusNoContent && status != http.StatusOK {
		return fmt.Errorf("concord 未接受配置 (HTTP %d): %s", status, strings.TrimSpace(string(body)))
	}
	// Keep the on-disk runtime in step for a later process restart.
	_, _ = e.writeRuntime(cfg)
	return nil
}

func (e *desktopEngine) Patch(p RuntimePatch) error {
	body := map[string]any{}
	if p.Mode != nil {
		body["mode"] = *p.Mode
	}
	if p.Tun != nil {
		body["tun"] = map[string]any{"enable": *p.Tun.Enable}
	}
	if p.MixedPort != nil {
		body["mixed-port"] = *p.MixedPort
	}
	if p.AllowLan != nil {
		body["allow-lan"] = *p.AllowLan
	}
	if p.BindAddress != nil {
		body["bind-address"] = *p.BindAddress
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	status, data, err := e.client.request(ctx, http.MethodPatch, "/configs", body)
	if err != nil {
		return err
	}
	if status != http.StatusNoContent && status != http.StatusOK {
		return fmt.Errorf("concord 未接受设置 (HTTP %d): %s", status, strings.TrimSpace(string(data)))
	}
	return nil
}

func (e *desktopEngine) NetworkChanged(string) {}

func (e *desktopEngine) Stop() bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.stopLocked()
	return true
}

func (e *desktopEngine) stopLocked() {
	if e.cmd == nil {
		return
	}
	cmd, done := e.cmd, e.done
	e.cmd, e.done = nil, nil
	if runtime.GOOS == "windows" {
		_ = cmd.Process.Kill()
	} else {
		_ = cmd.Process.Signal(os.Interrupt)
	}
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		_ = cmd.Process.Kill()
		<-done
	}
}
