package cxcore

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// ConcordVersion is the pinned concord revision this host drives
// (post-v0.1.1+3 main; see docs/upstream-divergence.md).
const ConcordVersion = "v0.1.1+7372071"
const concordRev = "7372071"

// engine is the concord instance behind the host protocol. Desktop and Web
// run it as a subprocess; Android links libconcord and drives its JSON-RPC
// session. Both expose concord's Clash REST controller on a loopback
// address the host proxies, so the standard API surface is concord's own.
type Engine interface {
	// Start brings the engine up on cfg. The controller must answer and
	// the mixed listener must accept before it returns nil.
	Start(cfg *RuntimeConfig) error
	// Apply replaces the whole runtime. An error means the previous
	// configuration is still authoritative (concord rejects a profile
	// that does not load and keeps the running one).
	Apply(cfg *RuntimeConfig) error
	// Patch applies a mode/TUN/listener patch without reloading providers.
	Patch(p RuntimePatch) error
	// NetworkChanged forwards a platform network change, if the engine
	// needs one (Android); the desktop subprocess watches routes itself.
	NetworkChanged(reason string)
	// Stop shuts the engine down and reports whether this process may
	// start a new one afterwards.
	Stop() bool
}

// registerPlatformHost applies the Android VpnService callbacks to
// concord. concord_set_platform_host drops the host (returns -1) while
// the core is not running, and a cold VPN restore registers the host
// before the engine starts, so registering must start the core first;
// without the host every outbound socket stays unprotected and deferred,
// and all nodes time out until a manual restart re-registers it.
func registerPlatformHost(enabled bool, start func() error, set func() int32) error {
	if enabled {
		if err := start(); err != nil {
			return err
		}
	}
	if set() != 0 {
		return errors.New("concord 未接受 VpnService 回调注册")
	}
	return nil
}

// EngineFactory builds the engine for a host controller. The internal
// controller address and secret are where concord's REST API must listen.
type EngineFactory func(home, addr, secret string) Engine

var engineFactory EngineFactory = func(home, addr, secret string) Engine {
	return newDesktopEngine(home, newEngineClient(addr, secret))
}

// SetEngineFactory replaces the engine constructor and returns a restore
// function. It exists for tests, which drive the host protocol against a
// fake concord instead of a real binary.
var engineFactoryOverridden bool

func SetEngineFactory(factory EngineFactory) func() {
	previous := engineFactory
	engineFactory = factory
	engineFactoryOverridden = true
	return func() {
		engineFactory = previous
		engineFactoryOverridden = false
	}
}

// concordHome is concord's own home subdirectory under the host home.
// Concord persists the applied configuration (including the internal
// controller secret) as <home>/config.yaml and keeps its caches there,
// so it must not share the host home, where config.yaml is the user's
// initial profile. Geodata is seeded here for the same reason.
func concordHome(home string) (string, error) {
	dir := filepath.Join(home, ".cx-concord")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", err
	}
	if err := EnsureGeodata(dir); err != nil {
		return "", err
	}
	return dir, nil
}

// engineClient talks to concord's internal controller.
type engineClient struct {
	addr   string
	secret string
	http   *http.Client
	proxy  *httputil.ReverseProxy
}

func newEngineClient(addr, secret string) *engineClient {
	c := &engineClient{addr: addr, secret: secret, http: &http.Client{Timeout: 20 * time.Second}}
	target := &url.URL{Scheme: "http", Host: addr}
	c.proxy = &httputil.ReverseProxy{
		Rewrite: func(r *httputil.ProxyRequest) {
			r.SetURL(target)
			r.Out.Header.Set("Authorization", "Bearer "+secret)
			if r.Out.URL.Query().Has("token") {
				q := r.Out.URL.Query()
				q.Set("token", secret)
				r.Out.URL.RawQuery = q.Encode()
			}
		},
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) {
			// A request retired by host shutdown (e.g. an outstanding
			// delay probe) is a gateway timeout, matching the embedded
			// core's cancelled-probe response, not a bad gateway.
			if r.Context().Err() != nil {
				writeJSONError(w, r, http.StatusGatewayTimeout, "内核已停止")
				return
			}
			writeJSONError(w, r, http.StatusBadGateway, "内核未响应")
		},
		FlushInterval: -1,
	}
	return c
}

func (c *engineClient) request(ctx context.Context, method, path string, body any) (int, []byte, error) {
	var reader io.Reader
	if body != nil {
		data, err := json.Marshal(body)
		if err != nil {
			return 0, nil, err
		}
		reader = bytes.NewReader(data)
	}
	req, err := http.NewRequestWithContext(ctx, method, "http://"+c.addr+path, reader)
	if err != nil {
		return 0, nil, err
	}
	req.Header.Set("Authorization", "Bearer "+c.secret)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := c.http.Do(req)
	if err != nil {
		return 0, nil, err
	}
	defer resp.Body.Close()
	// A large subscription's /proxies or /connections can exceed a few
	// megabytes; cap generously and report truncation instead of handing
	// callers half a JSON document to misparse.
	const maxEngineResponse = 64 << 20
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxEngineResponse+1))
	if err == nil && len(data) > maxEngineResponse {
		return resp.StatusCode, nil, errors.New("内核响应过大")
	}
	return resp.StatusCode, data, err
}

// ready polls /version until concord answers or the deadline passes.
func (c *engineClient) ready(ctx context.Context) error {
	deadline := time.Now().Add(20 * time.Second)
	for {
		status, _, err := c.request(ctx, http.MethodGet, "/version", nil)
		if err == nil && status == http.StatusOK {
			return nil
		}
		if time.Now().After(deadline) {
			if err != nil {
				return fmt.Errorf("concord 内核未就绪: %w", err)
			}
			return errors.New("concord 内核未就绪")
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(100 * time.Millisecond):
		}
	}
}

type engineGeneral struct {
	Mode      string `json:"mode"`
	MixedPort int    `json:"mixed-port"`
	Tun       struct {
		Enable bool `json:"enable"`
	} `json:"tun"`
}

func (c *engineClient) general(ctx context.Context) (*engineGeneral, error) {
	status, data, err := c.request(ctx, http.MethodGet, "/configs", nil)
	if err != nil || status != http.StatusOK {
		return nil, fmt.Errorf("读取内核配置失败 (HTTP %d)", status)
	}
	var general engineGeneral
	if json.Unmarshal(data, &general) != nil {
		return nil, errors.New("内核配置响应格式不正确")
	}
	return &general, nil
}

// proxyType returns a proxy or group's type as concord reports it.
func (c *engineClient) proxyType(ctx context.Context, name string) (string, bool) {
	status, data, err := c.request(ctx, http.MethodGet, "/proxies/"+url.PathEscape(name), nil)
	if err != nil || status != http.StatusOK {
		return "", false
	}
	var proxy struct {
		Type string `json:"type"`
	}
	if json.Unmarshal(data, &proxy) != nil {
		return "", false
	}
	return proxy.Type, true
}

var groupTypes = map[string]bool{
	"Selector": true, "URLTest": true, "Fallback": true,
	"LoadBalance": true, "Relay": true,
}

// freeLoopbackAddr reserves an ephemeral loopback controller address.
func freeLoopbackAddr() (string, error) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return "", err
	}
	addr := ln.Addr().String()
	_ = ln.Close()
	return addr, nil
}

// loopbackOccupied reports whether something now listens on addr. Used to
// tell a lost bind race (retry on a fresh address) from a real start error.
func loopbackOccupied(addr string) bool {
	conn, err := net.DialTimeout("tcp", addr, 300*time.Millisecond)
	if err != nil {
		return false
	}
	_ = conn.Close()
	return true
}

// delayProbes bounds concurrent latency probes and lets a configuration
// change cancel the previous configuration's probes before applying.
const maxDelayProbes = 12
const delayDrainTimeout = 250 * time.Millisecond

var errDelayBusy = errors.New("上次测速尚未结束，配置未更改，请稍后重试")

type delayProbes struct {
	mu      sync.Mutex
	active  [maxDelayProbes]context.CancelFunc
	count   int
	drained chan struct{}
}

func (p *delayProbes) begin(cancel context.CancelFunc) func() {
	p.mu.Lock()
	defer p.mu.Unlock()
	for i, active := range p.active {
		if active != nil {
			continue
		}
		p.active[i] = cancel
		if p.count == 0 {
			p.drained = make(chan struct{})
		}
		p.count++
		return func() {
			p.mu.Lock()
			p.active[i] = nil
			p.count--
			if p.count == 0 {
				close(p.drained)
			}
			p.mu.Unlock()
		}
	}
	return nil
}

// interrupt cancels in-flight probes. Callers hold coreMu exclusively so no
// new probe can be admitted against the configuration being replaced.
func (p *delayProbes) interrupt() error {
	p.mu.Lock()
	if p.count == 0 {
		p.mu.Unlock()
		return nil
	}
	drained := p.drained
	for _, cancel := range p.active {
		if cancel != nil {
			cancel()
		}
	}
	p.mu.Unlock()
	select {
	case <-drained:
		return nil
	case <-time.After(delayDrainTimeout):
		return errDelayBusy
	}
}

type delayTarget struct {
	provider, name string
	bulk           bool
}

// Split before decoding. Proxy and provider names may themselves contain '/'.
func matchDelayTarget(escaped string) (delayTarget, bool) {
	var provider, name string
	parts := strings.SplitN(strings.TrimSuffix(escaped, "/"), "/", 7)
	switch {
	case len(parts) == 4 && parts[1] == "group" && parts[3] == "delay",
		len(parts) == 5 && parts[1] == "providers" && parts[2] == "proxies" && parts[4] == "healthcheck":
		return delayTarget{bulk: true}, true
	case len(parts) == 4 && parts[1] == "proxies" && parts[3] == "delay":
		name = parts[2]
	case len(parts) == 6 && parts[1] == "providers" && parts[2] == "proxies" && parts[5] == "healthcheck" && parts[3] != "":
		provider, name = parts[3], parts[4]
	default:
		return delayTarget{}, false
	}
	provider, err := url.PathUnescape(provider)
	name, nameErr := url.PathUnescape(name)
	return delayTarget{provider: provider, name: name}, err == nil && nameErr == nil && name != ""
}
