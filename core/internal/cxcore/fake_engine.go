//go:build cx_fake

package cxcore

// Fake concord engine for tests: serves the slice of concord's Clash REST
// controller the host protocol exercises and binds the mixed listener for
// real, so host tests run without a concord binary. A payload containing
// "reject-me" is refused on apply, as concord refuses a profile that does
// not load. Excluded from production builds by the cx_fake tag.

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"

	"go.yaml.in/yaml/v3"

	"github.com/gobwas/ws"
	"github.com/gobwas/ws/wsutil"
)

// Factory returns a EngineFactory backed by the fake.
func FakeEngineFactory() EngineFactory {
	return func(home, addr, secret string) Engine {
		return &fakeEngine{addr: addr, secret: secret, proxies: map[string]fakeProxy{}}
	}
}

type fakeProxy struct {
	Name string   `json:"name"`
	Type string   `json:"type"`
	Now  string   `json:"now,omitempty"`
	All  []string `json:"all,omitempty"`
}

type fakeEngine struct {
	addr   string
	secret string

	mu             sync.Mutex
	server         *http.Server
	listener       net.Listener
	mixed          net.Listener
	mode           string
	mixedPort      int
	tun            bool
	allowLan       bool
	proxies        map[string]fakeProxy
	networkChanges int
	closedAll      int
	closedIDs      []string
	refreshed      []string
}

func (e *fakeEngine) Start(cfg *RuntimeConfig) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	if err := e.applyLocked(cfg); err != nil {
		return err
	}
	ln, err := net.Listen("tcp", e.addr)
	if err != nil {
		return err
	}
	e.listener = ln
	e.server = &http.Server{Handler: http.HandlerFunc(e.serve)}
	go func() { _ = e.server.Serve(ln) }()
	return nil
}

func (e *fakeEngine) Apply(cfg *RuntimeConfig) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.applyLocked(cfg)
}

func (e *fakeEngine) applyLocked(cfg *RuntimeConfig) error {
	if strings.Contains(string(cfg.Payload), "reject-me") {
		return errors.New("fake concord rejected the profile")
	}
	if cfg.MixedPort > 0 && cfg.MixedPort != e.mixedPort {
		ln, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", cfg.MixedPort))
		if err != nil {
			return err
		}
		if e.mixed != nil {
			_ = e.mixed.Close()
		}
		e.mixed = ln
		go acceptLoop(ln)
	}
	// Concord refuses a rule whose target does not exist.
	known := map[string]bool{"DIRECT": true, "REJECT": true, "COMPATIBLE": true, "PASS": true}
	for _, group := range cfg.ProxyGroups {
		if name, _ := group["name"].(string); name != "" {
			known[name] = true
		}
	}
	for _, rule := range cfg.Rules {
		parts := strings.Split(rule, ",")
		target := strings.TrimSpace(parts[len(parts)-1])
		if target == "no-resolve" && len(parts) > 1 {
			target = strings.TrimSpace(parts[len(parts)-2])
		}
		if !known[target] {
			return fmt.Errorf("fake concord: rule target %q does not exist", target)
		}
	}
	e.mode = cfg.Mode
	e.mixedPort = cfg.MixedPort
	e.tun = cfg.Tun.Enable
	e.allowLan = cfg.AllowLan
	e.proxies = map[string]fakeProxy{
		"DIRECT": {Name: "DIRECT", Type: "Direct"},
		"REJECT": {Name: "REJECT", Type: "Reject"},
	}
	// Leaf proxies from the payload so probe plans see real members.
	var doc struct {
		Proxies []struct {
			Name string `yaml:"name"`
			Type string `yaml:"type"`
		} `yaml:"proxies"`
	}
	_ = yaml.Unmarshal(cfg.Payload, &doc)
	for _, leaf := range doc.Proxies {
		if leaf.Name != "" {
			e.proxies[leaf.Name] = fakeProxy{Name: leaf.Name, Type: title(leaf.Type)}
		}
	}
	for _, group := range cfg.ProxyGroups {
		name, _ := group["name"].(string)
		kind, _ := group["type"].(string)
		if name == "" {
			continue
		}
		entry := fakeProxy{Name: name, Type: title(kind)}
		if members, ok := group["proxies"].([]any); ok {
			for _, member := range members {
				if text, ok := member.(string); ok {
					entry.All = append(entry.All, text)
				}
			}
			if len(entry.All) > 0 {
				entry.Now = entry.All[0]
			}
		}
		e.proxies[name] = entry
	}
	return nil
}

func title(kind string) string {
	switch strings.ToLower(kind) {
	case "select":
		return "Selector"
	case "url-test":
		return "URLTest"
	case "fallback":
		return "Fallback"
	case "load-balance":
		return "LoadBalance"
	case "relay":
		return "Relay"
	default:
		return kind
	}
}

func acceptLoop(ln net.Listener) {
	for {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		_ = conn.Close()
	}
}

func (e *fakeEngine) Patch(p RuntimePatch) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	if p.Mode != nil {
		e.mode = *p.Mode
	}
	if p.Tun != nil {
		e.tun = *p.Tun.Enable
	}
	if p.AllowLan != nil {
		e.allowLan = *p.AllowLan
	}
	if p.MixedPort != nil && *p.MixedPort != e.mixedPort {
		if *p.MixedPort < 0 || *p.MixedPort > 65535 {
			return errors.New("mixed-port out of range")
		}
		if *p.MixedPort > 0 {
			ln, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", *p.MixedPort))
			if err != nil {
				return err
			}
			if e.mixed != nil {
				_ = e.mixed.Close()
			}
			e.mixed = ln
			go acceptLoop(ln)
		}
		e.mixedPort = *p.MixedPort
	}
	return nil
}

func (e *fakeEngine) NetworkChanged(string) {
	e.mu.Lock()
	e.networkChanges++
	e.mu.Unlock()
}

func (e *fakeEngine) Stop() bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.server != nil {
		_ = e.server.Close()
		e.server = nil
	}
	if e.mixed != nil {
		_ = e.mixed.Close()
		e.mixed = nil
	}
	return true
}

func (e *fakeEngine) serve(w http.ResponseWriter, r *http.Request) {
	if r.Header.Get("Authorization") != "Bearer "+e.secret && r.URL.Query().Get("token") != e.secret {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	e.mu.Lock()
	mode, mixedPort, tun, allowLan := e.mode, e.mixedPort, e.tun, e.allowLan
	proxies := e.proxies
	e.mu.Unlock()
	write := func(value any) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(value)
	}
	switch {
	case r.URL.Path == "/version":
		write(map[string]any{"meta": true, "version": ConcordVersion})
	case r.URL.Path == "/configs" && r.Method == http.MethodGet:
		write(map[string]any{
			"mode": mode, "mixed-port": mixedPort, "port": 0, "socks-port": 0,
			"redir-port": 0, "tproxy-port": 0, "allow-lan": allowLan,
			"tun": map[string]any{"enable": tun},
		})
	case r.URL.Path == "/proxies" && r.Method == http.MethodGet:
		write(map[string]any{"proxies": proxies})
	case strings.HasPrefix(r.URL.Path, "/proxies/"):
		rest := strings.TrimPrefix(r.URL.Path, "/proxies/")
		if name, tail, ok := strings.Cut(rest, "/"); ok && tail == "delay" {
			if _, found := proxies[name]; !found {
				w.WriteHeader(http.StatusNotFound)
				return
			}
			write(map[string]any{"delay": 1})
			return
		}
		entry, found := proxies[rest]
		if !found {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		if r.Method == http.MethodPut {
			var req struct {
				Name string `json:"name"`
			}
			_ = json.NewDecoder(r.Body).Decode(&req)
			e.mu.Lock()
			entry.Now = req.Name
			e.proxies[rest] = entry
			e.mu.Unlock()
			w.WriteHeader(http.StatusNoContent)
			return
		}
		write(entry)
	case strings.HasPrefix(r.URL.Path, "/providers/"):
		if r.Method == http.MethodPut {
			e.mu.Lock()
			e.refreshed = append(e.refreshed, r.URL.Path)
			e.mu.Unlock()
			w.WriteHeader(http.StatusNoContent)
			return
		}
		write(map[string]any{"providers": map[string]any{}})
	case r.URL.Path == "/connections":
		if r.Method == http.MethodDelete {
			e.mu.Lock()
			e.closedAll++
			e.mu.Unlock()
			w.WriteHeader(http.StatusNoContent)
			return
		}
		connections := []any{}
		for name, entry := range proxies {
			if groupTypes[entry.Type] {
				connections = append(connections, map[string]any{
					"id": "conn-" + name, "chains": []string{entry.Now, name},
				})
			}
		}
		write(map[string]any{"connections": connections, "downloadTotal": 0, "uploadTotal": 0})
	case strings.HasPrefix(r.URL.Path, "/connections/"):
		if r.Method == http.MethodDelete {
			e.mu.Lock()
			e.closedIDs = append(e.closedIDs, strings.TrimPrefix(r.URL.Path, "/connections/"))
			e.mu.Unlock()
			w.WriteHeader(http.StatusNoContent)
			return
		}
		w.WriteHeader(http.StatusNotFound)
	case r.URL.Path == "/traffic" || r.URL.Path == "/logs" || r.URL.Path == "/memory":
		e.stream(w, r)
	default:
		w.WriteHeader(http.StatusNotFound)
	}
}

func (e *fakeEngine) stream(w http.ResponseWriter, r *http.Request) {
	conn, _, _, err := ws.UpgradeHTTP(r, w)
	if err != nil {
		return
	}
	defer conn.Close()
	frame := map[string]any{"up": 0, "down": 0, "upTotal": 0, "downTotal": 0}
	if r.URL.Path == "/logs" {
		frame = map[string]any{"type": "info", "payload": "fake concord log"}
	}
	if r.URL.Path == "/memory" {
		frame = map[string]any{"inuse": 0, "oslimit": 0}
	}
	data, _ := json.Marshal(frame)
	ticker := time.NewTicker(100 * time.Millisecond)
	defer ticker.Stop()
	for {
		if err := wsutil.WriteServerText(conn, data); err != nil {
			return
		}
		select {
		case <-r.Context().Done():
			return
		case <-ticker.C:
		}
	}
}
