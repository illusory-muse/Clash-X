package cxcore

import (
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/listener"
)

func TestMobileSnapshotSource(t *testing.T) {
	directory := t.TempDir()
	home := filepath.Join(directory, "core")
	if err := os.Mkdir(home, 0700); err != nil {
		t.Fatal(err)
	}
	constant.SetHomeDir(home)
	constant.SetConfig(filepath.Join(home, "runtime.yaml"))
	const base = "mode: rule\nmixed-port: 7890\nrules: ['MATCH,DIRECT']\n"
	const privileged = "authentication: ['fixture:example']\ndns: {enable: true, listen: '127.0.0.1:1053'}\n"
	state := fmt.Sprintf(`{"version":2,"activeProfileId":"local","profiles":[{"id":"local","name":"local","url":"","rawYaml":%q,"updatedAt":"2026-01-01T00:00:00Z"}]}`, base+privileged)
	if err := os.WriteFile(filepath.Join(directory, "profiles-v2.json"), []byte(state), 0600); err != nil {
		t.Fatal(err)
	}
	for _, fd := range []int{0, 77} {
		parse := func(snapshot string) (*config.Config, error) {
			return ParseMobileConfig([]byte(snapshot), "127.0.0.1:9090", "test", fd)
		}
		for _, invalid := range []string{
			base, base + privileged, "# clashx-origin: local\n" + base, "\x00CX1 unknown\n" + base,
			subscriptionSnapshot + localSnapshot + base, localSnapshot + subscriptionSnapshot + base,
			subscriptionSnapshot + base + privileged,
		} {
			if _, err := parse(invalid); !errors.Is(err, errInvalidProfiles) {
				t.Errorf("invalid origin or permissions (fd=%d): %q: %v", fd, invalid, err)
			}
		}
		local, err := parse(localSnapshot + base + privileged)
		if err != nil || len(local.Users) != 1 || local.DNS.Listen != "127.0.0.1:1053" {
			t.Fatalf("local auth/DNS (fd=%d): %v", fd, err)
		}
		if _, err := parse(subscriptionSnapshot + base); err != nil {
			t.Fatalf("sanitized subscription (fd=%d): %v", fd, err)
		}
		for _, field := range []string{
			"<<: {allow-lan: true}", "port: 1080", "listeners: [{name: test, type: mixed, port: 1080}]",
			"tunnels: ['tcp,127.0.0.1:8080,example.org:80,DIRECT']", "ntp: {enable: true}",
			"dns: {listen: '127.0.0.1:1053'}", "authentication: ['fixture:example']", "routing-mark: 4",
			"external-controller-pipe: test", "tls: {certificate: cert.pem}", "geo-auto-update: true",
			"proxy-providers: {x: {Type: http, URL: 'https://example.org/list', Path: rules/other}}",
			"rule-providers: {x: {type: file, Path: profiles.json}}",
		} {
			if _, err := parse(subscriptionSnapshot + "# clashx-origin: local\n" + base + field); err == nil {
				t.Errorf("subscription (fd=%d) accepted %s", fd, field)
			}
		}
	}
}

func TestMobileSnapshotSizeLimitExcludesHeader(t *testing.T) {
	home := t.TempDir()
	constant.SetHomeDir(home)
	path := filepath.Join(home, "runtime.yaml")
	constant.SetConfig(path)
	for _, header := range []string{localSnapshot, subscriptionSnapshot} {
		if err := os.WriteFile(path, []byte(header+"mode: rule\n#"), 0600); err != nil {
			t.Fatal(err)
		}
		if err := os.Truncate(path, int64(maxControllerBody+len(header))); err != nil {
			t.Fatal(err)
		}
		for _, read := range []func(string) ([]byte, error){ReadMobileRuntimeFile, func(path string) ([]byte, error) {
			return readConfigPath(path, int64(maxMobileSnapshot))
		}} {
			data, err := read(path)
			if err != nil || len(data) != maxControllerBody+len(header) {
				t.Fatalf("full framed snapshot: %d, %v", len(data), err)
			}
			if _, err := ParseMobileConfig(append(data, 'x'), "127.0.0.1:9090", "test", 0); !errors.Is(err, errProfilesTooLarge) {
				t.Fatalf("oversized YAML: %v", err)
			}
		}
	}
}

func TestMobileConfigUsesOnlyCurrentDescriptor(t *testing.T) {
	home := t.TempDir()
	constant.SetHomeDir(home)
	constant.SetConfig(filepath.Join(home, "runtime.yaml"))
	data := []byte(subscriptionSnapshot + `
mixed-port: 7890
mode: global
ipv6: false
tun: {enable: true, file-descriptor: 71, auto-route: true, auto-detect-interface: true}
dns: {enable: true, enhanced-mode: fake-ip, fake-ip-range: 198.18.0.1/16}
rules: ["MATCH,DIRECT"]
`)
	for _, fd := range []int{0, 42, 0} {
		cfg, err := ParseMobileConfig(data, "127.0.0.1:9090", "test", fd)
		if err != nil {
			t.Fatal(err)
		}
		if cfg.Controller.ExternalController != "127.0.0.1:9090" || cfg.Controller.Secret != "test" || cfg.General.MixedPort != 7890 {
			t.Fatal("unexpected controller or mixed port")
		}
		tun := cfg.General.Tun
		if tun.Enable != (fd != 0) || tun.FileDescriptor != fd || tun.AutoRoute || tun.AutoDetectInterface {
			t.Fatalf("unexpected TUN for fd=%d: %+v", fd, tun)
		}
		if tun.Stack != constant.TunMixed || !slices.Equal(tun.DNSHijack, []string{"any:53"}) || tun.Inet4Address[0].String() != "198.18.0.1/30" {
			t.Fatalf("unexpected Android network settings: %+v", tun)
		}
	}
	for _, fd := range []int{-1, 1, 2} {
		if _, err := ParseMobileConfig(data, "127.0.0.1:9090", "test", fd); err == nil {
			t.Fatalf("accepted invalid descriptor %d", fd)
		}
	}
}

func TestMobileRejectsEmptyAndNonMappingConfig(t *testing.T) {
	for _, data := range []string{"", "  ", "# not a config\n", "null", "~", "{}", "[]", "rules: [", "mode: rule\n---\nmode: direct", "proxy-providers: {bad: {path: runtime-local.yaml}}"} {
		if _, err := ParseMobileConfig([]byte(localSnapshot+data), "127.0.0.1:9090", "test", 0); err == nil {
			t.Errorf("accepted %q", data)
		}
	}
}

func TestMobileTunFailureIsReportedAndLocalCoreCanRecover(t *testing.T) {
	home := t.TempDir()
	constant.SetHomeDir(home)
	constant.SetConfig(filepath.Join(home, "runtime.yaml"))
	t.Cleanup(StopAll)
	data := []byte(subscriptionSnapshot + "mode: rule\nrules: [\"MATCH,DIRECT\"]\n")
	file, err := os.Open(os.DevNull)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	port := freePort(t)
	addr := fmt.Sprintf("127.0.0.1:%d", port)
	cfg, err := ParseMobileConfig(data, addr, "test", int(file.Fd()))
	if err != nil {
		t.Fatal(err)
	}
	// Trigger a real listener error before sing-tun takes ownership of the fd.
	cfg.General.Tun.DNSHijack = []string{"invalid-address"}
	if err := ApplyMobileConfig(cfg, nil); err == nil {
		t.Fatal("reported VPN success without a working TUN listener")
	}
	local, err := ParseMobileConfig(data, addr, "test", 0)
	if err != nil {
		t.Fatal(err)
	}
	local.General.MixedPort = freePort(t, port)
	if err := ApplyMobileConfig(local, nil); err != nil {
		t.Fatal(err)
	}
	if listener.GetTunConf().Enable || listener.GetPorts().MixedPort != local.General.MixedPort {
		t.Fatal("local-only core did not recover after failed VPN start")
	}
	if _, err := getVersion(port, "wrong"); err == nil {
		t.Fatal("controller accepted an invalid secret")
	}
	waitVersion(t, port, "test")
}

func TestMobileServiceReloadKeepsEndpointAndPreviousConfiguration(t *testing.T) {
	home := t.TempDir()
	constant.SetHomeDir(home)
	path := filepath.Join(home, "candidate.yaml")
	constant.SetConfig(path)
	port := freePort(t)
	mixed := freePort(t, port)
	addr := fmt.Sprintf("127.0.0.1:%d", port)
	yaml := fmt.Sprintf("mixed-port: %d\nmode: rule\nrules: [\"MATCH,DIRECT\"]\n", mixed)
	initial := subscriptionSnapshot + yaml
	cfg, err := ParseMobileConfig([]byte(initial), addr, "test", 0)
	if err != nil {
		t.Fatal(err)
	}
	if err := ApplyMobileConfig(cfg, nil); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(StopAll)
	waitVersion(t, port, "test")
	owner := currentController
	replace := func(data string) error {
		t.Helper()
		if err := os.WriteFile(path, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
		return ReloadMobileConfig(path)
	}
	if err := replace(localSnapshot + fmt.Sprintf("mixed-port: %d\nmode: direct\nport: %d\ntun: {enable: true, file-descriptor: 71}\nrules: [\"MATCH,DIRECT\"]", port, mixed)); err != nil {
		t.Fatal(err)
	}
	for _, bad := range []string{
		yaml, localSnapshot + "rules: [", localSnapshot + "mixed-port: 0\nproxy-providers: {a: {path: runtime.yaml}}",
		initial + "authentication: ['fixture:example']",
	} {
		if err := replace(bad); !errors.Is(err, ErrMobileReloadRejected) {
			t.Fatalf("expected confirmed rejection, got %v", err)
		}
	}
	for _, name := range []string{"", filepath.Join(home, "missing.yaml")} {
		if err := ReloadMobileConfig(name); !errors.Is(err, ErrMobileReloadRejected) {
			t.Fatalf("missing candidate was not rejected: %v", err)
		}
	}
	if resp, _ := controlRequest(t, "PATCH", "http://"+addr+"/configs", "test", []byte(`{"mode":"global"}`)); resp.StatusCode != 403 {
		t.Fatal("direct config command accepted on Android")
	}
	if currentController != owner || listener.GetTunConf().Enable || owner.runtime.active.General.Mode.String() != "direct" || listener.GetPorts().MixedPort != mixed {
		t.Fatal("mobile service or accepted runtime was lost")
	}
	waitVersion(t, port, "test")
	if err := replace(initial); err != nil {
		t.Fatal(err)
	}
	assertMixedBound(t, mixed)

	// A failed rollback takes precedence even if the next candidate is
	// missing. It is unsafe to keep advertising the old endpoint here.
	coreMu.Lock()
	owner.runtime.uncertain = true
	coreMu.Unlock()
	if err := ReloadMobileConfig(""); !errors.Is(err, errRestoreRuntime) || errors.Is(err, ErrMobileReloadRejected) {
		t.Fatalf("uncertain engine reported a normal rejection: %v", err)
	}
	StopAll()
	if err := ReloadMobileConfig(path); err == nil || errors.Is(err, ErrMobileReloadRejected) {
		t.Fatalf("stopped engine reported an authoritative result: %v", err)
	}
}

func TestMobileStartReselectsPortOnlyOnNewEngine(t *testing.T) {
	for _, protocol := range []string{"tcp", "udp"} {
		t.Run(protocol, func(t *testing.T) {
			home := t.TempDir()
			path := filepath.Join(home, "runtime.yaml")
			constant.SetHomeDir(home)
			constant.SetConfig(path)
			t.Cleanup(StopAll)

			tcp, err := net.Listen("tcp4", "127.0.0.1:0")
			if err != nil {
				t.Fatal(err)
			}
			defer tcp.Close()
			requested := tcp.Addr().(*net.TCPAddr).Port
			controller := fmt.Sprintf("127.0.0.1:%d", freePort(t))
			release := tcp.Close
			if protocol == "udp" {
				udp, err := net.ListenPacket("udp4", tcp.Addr().String())
				if err != nil {
					t.Fatal(err)
				}
				defer udp.Close()
				release = udp.Close
				_ = tcp.Close()
			}
			profile := subscriptionSnapshot + fmt.Sprintf("mixed-port: %d\nmode: rule\nrules: [\"MATCH,DIRECT\"]\n", requested)
			if err := os.WriteFile(path, []byte(profile), 0600); err != nil {
				t.Fatal(err)
			}
			start := func() int {
				t.Helper()
				data, err := ReadMobileRuntimeFile(path)
				if err != nil || string(data) != profile {
					t.Fatalf("request on disk changed: %q (%v)", data, err)
				}
				cfg, err := ParseMobileConfig(data, controller, "test", 0)
				if err != nil {
					t.Fatal(err)
				}
				if err := SelectMobileMixedPort(cfg); err != nil {
					t.Fatal(err)
				}
				if err := ApplyMobileConfig(cfg, nil); err != nil {
					t.Fatal(err)
				}
				port := listener.GetPorts().MixedPort
				if port != cfg.General.MixedPort || port < 1 {
					t.Fatalf("selected %d, got %d", cfg.General.MixedPort, port)
				}
				assertMixedBound(t, port)
				if probe, err := net.ListenPacket("udp4", fmt.Sprintf("127.0.0.1:%d", port)); err == nil {
					_ = probe.Close()
					t.Fatalf("missing UDP listener on %d", port)
				}
				return port
			}
			actual := start()
			if actual == requested || actual == 7890 {
				t.Fatalf("expected ephemeral port on %s conflict, got %d", protocol, actual)
			}
			if err := release(); err != nil {
				t.Fatal(err)
			}
			if err := ReloadMobileConfig(path); err != nil || listener.GetPorts().MixedPort != actual {
				t.Fatalf("reload moved live port or failed: %v", err)
			}
			StopAll()
			// Simulate another process taking the obsolete allocation.
			busy, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", actual))
			if err != nil {
				t.Fatal(err)
			}
			defer busy.Close()
			if port := start(); port != requested {
				t.Fatalf("restart selected %d instead of %d", port, requested)
			}
		})
	}
}

func TestMobileSelectionUsesEffectiveBindAddress(t *testing.T) {
	busy, err := net.Listen("tcp4", "127.0.0.2:0")
	if err != nil {
		t.Skip("second loopback address unavailable")
	}
	defer busy.Close()
	port := busy.Addr().(*net.TCPAddr).Port
	if probePort(fmt.Sprintf("127.0.0.1:%d", port), true) != nil {
		t.Skip("loopback comparison port already occupied")
	}
	home := t.TempDir()
	constant.SetHomeDir(home)
	constant.SetConfig(filepath.Join(home, "runtime.yaml"))
	for _, lan := range []bool{false, true} {
		data := localSnapshot + fmt.Sprintf("mixed-port: %d\nallow-lan: %t\nbind-address: 127.0.0.2\nmode: rule", port, lan)
		cfg, err := ParseMobileConfig([]byte(data), "127.0.0.1:9090", "test", 0)
		if err != nil {
			t.Fatal(err)
		}
		if err := SelectMobileMixedPort(cfg); err != nil || (cfg.General.MixedPort != port) != lan {
			t.Fatalf("allow-lan=%t chose %d for %d: %v", lan, cfg.General.MixedPort, port, err)
		}
	}
}

func TestMobileStartDefaultAndReservedPorts(t *testing.T) {
	home := t.TempDir()
	constant.SetHomeDir(home)
	constant.SetConfig(filepath.Join(home, "runtime.yaml"))
	for _, request := range []int{0, -1, 65536} {
		cfg, err := ParseMobileConfig([]byte(subscriptionSnapshot+fmt.Sprintf("mixed-port: %d\nmode: rule", request)), "127.0.0.1:9090", "test", 0)
		if err != nil {
			t.Fatal(err)
		}
		defaultFree := probePort("127.0.0.1:7890", true) == nil
		if err := SelectMobileMixedPort(cfg); err != nil || (cfg.General.MixedPort == 7890) != defaultFree {
			t.Fatalf("request %d chose %d, default available: %t, error: %v", request, cfg.General.MixedPort, defaultFree, err)
		}
	}
	port := freePort(t)
	controller := fmt.Sprintf("127.0.0.1:%d", port)
	cfg, err := ParseMobileConfig([]byte(subscriptionSnapshot+fmt.Sprintf("mixed-port: %d\nmode: rule", port)), controller, "test", 0)
	if err != nil {
		t.Fatal(err)
	}
	if err := SelectMobileMixedPort(cfg); err != nil || cfg.General.MixedPort == port {
		t.Fatalf("controller conflict not avoided: %v", err)
	}
	custom := freePort(t, port)
	for _, host := range []string{"127.0.0.1", "0.0.0.0", "127.0.0.2"} {
		payload := localSnapshot + fmt.Sprintf("mixed-port: %d\nlisteners: [{name: local, type: mixed, listen: %s, port: %d}]", custom, host, custom)
		cfg, err := ParseMobileConfig([]byte(payload), controller, "test", 0)
		if err != nil {
			t.Fatal(err)
		}
		if err := SelectMobileMixedPort(cfg); err != nil || (cfg.General.MixedPort == custom) != (host == "127.0.0.2") {
			t.Fatalf("custom listener on %s:%d, selected %d: %v", host, custom, cfg.General.MixedPort, err)
		}
	}
}
