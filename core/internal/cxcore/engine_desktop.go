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

	mu      sync.Mutex
	child   *childProc
	lastCfg *RuntimeConfig
	onExit  func(error)
}

// childProc is one concord generation. The goroutine that starts it also
// waits on it, locked to its OS thread: Linux Pdeathsig fires when the
// creating thread exits, and an unlocked goroutine's thread can be retired
// by the runtime while the child is healthy.
type childProc struct {
	cmd         *exec.Cmd
	done        chan struct{}
	err         error
	armed       bool // start succeeded; an exit now is unexpected
	intentional bool // Stop asked for this exit
}

func newDesktopEngine(home string, client *engineClient) *desktopEngine {
	return &desktopEngine{home: home, client: client}
}

// setExitHandler registers the unexpected-exit callback (host shutdown, so
// the supervisor's restart path runs as it did for the embedded core).
func (e *desktopEngine) setExitHandler(handler func(error)) {
	e.mu.Lock()
	e.onExit = handler
	e.mu.Unlock()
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
	if e.child != nil {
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
	child := &childProc{cmd: cmd, done: make(chan struct{})}
	started := make(chan error, 1)
	go e.watchChild(child, started)
	if err := <-started; err != nil {
		<-child.done
		return fmt.Errorf("启动 concord 内核失败: %w", err)
	}
	e.child = child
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
		child.armed = true
		e.lastCfg = cfg
		return nil
	case <-child.done:
		e.child = nil
		return fmt.Errorf("concord 内核启动后退出: %v", child.err)
	}
}

// watchChild starts the child on a locked thread, waits for it, and reports
// an armed, unintentional exit to the host. Without this a crashed concord
// left the host serving snapshots while every proxied call 502'd, and the
// supervisor only restarts on host exit (the embedded core died with it).
func (e *desktopEngine) watchChild(child *childProc, started chan<- error) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	if err := child.cmd.Start(); err != nil {
		child.err = err
		close(child.done)
		started <- err
		return
	}
	started <- nil
	child.err = child.cmd.Wait()
	close(child.done)
	e.mu.Lock()
	armed, intentional := child.armed, child.intentional
	if e.child == child {
		e.child = nil
	}
	handler := e.onExit
	e.mu.Unlock()
	if armed && !intentional && handler != nil {
		handler(child.err)
	}
}

func (e *desktopEngine) running() bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.child == nil {
		return false
	}
	select {
	case <-e.child.done:
		e.child = nil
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
	// force=true: without it concord keeps the previous profile's listener
	// settings (allow-lan, bind-address, mixed-port) over the new payload,
	// so a mixed-port change would fail verification and roll back, and an
	// allow-lan change would be silently dropped. A whole-profile apply
	// must mean the whole profile, as with the embedded core.
	status, body, err := e.client.request(ctx, http.MethodPut, "/configs?force=true", map[string]string{"payload": string(payload)})
	if err != nil {
		if !e.running() {
			return e.Start(cfg)
		}
		return fmt.Errorf("concord 未接受配置: %w", err)
	}
	if status != http.StatusNoContent && status != http.StatusOK {
		return fmt.Errorf("concord 未接受配置 (HTTP %d): %s", status, strings.TrimSpace(string(body)))
	}
	// Keep the on-disk runtime in step for a later process restart. A
	// failed write must surface: the transaction rolls back to the old
	// profile instead of leaving disk and engine describing different
	// configurations.
	if _, err := e.writeRuntime(cfg); err != nil {
		return fmt.Errorf("保存运行时配置失败: %w", err)
	}
	e.mu.Lock()
	e.lastCfg = cfg
	e.mu.Unlock()
	return nil
}

func (e *desktopEngine) Patch(p RuntimePatch) error {
	if !e.running() {
		// Self-heal like Apply: restart on the last applied profile, then
		// patch. (The exit watcher normally takes the host down first;
		// this covers the race where a patch arrives before it fires.)
		e.mu.Lock()
		last := e.lastCfg
		e.mu.Unlock()
		if last == nil {
			return errors.New("concord 内核未运行")
		}
		if err := e.Start(last); err != nil {
			return err
		}
	}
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
	e.mu.Lock()
	last := e.lastCfg
	e.mu.Unlock()
	if last != nil {
		// Fold the patch into the payload too, and persist it: a restart
		// from lastCfg (self-heal above, or the on-disk runtime after a
		// host restart) must not resurrect the pre-patch settings.
		next := p.appliedTo(last)
		payload, err := p.appliedPayload(last.Payload)
		if err != nil {
			return err
		}
		next.Payload = payload
		if _, err := e.writeRuntime(next); err != nil {
			return fmt.Errorf("保存运行时配置失败: %w", err)
		}
		e.mu.Lock()
		e.lastCfg = next
		e.mu.Unlock()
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
	if e.child == nil {
		return
	}
	child := e.child
	e.child = nil
	child.intentional = true
	// Windows has no SIGTERM for a console-less child and concord installs
	// no console handler we can reach; Kill is the only stop there. Other
	// platforms get SIGINT and a grace period first.
	if runtime.GOOS == "windows" {
		_ = child.cmd.Process.Kill()
	} else {
		_ = child.cmd.Process.Signal(os.Interrupt)
	}
	select {
	case <-child.done:
	case <-time.After(5 * time.Second):
		_ = child.cmd.Process.Kill()
		<-child.done
	}
}
