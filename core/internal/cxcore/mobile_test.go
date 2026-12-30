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
	const privileged = "allow-lan: true\nbind-address: 0.0.0.0\nport: 1080\nlisteners: [{name: test, type: mixed, port: 1080}]\n" +
		"tunnels: ['tcp,127.0.0.1:8080,example.org:80,DIRECT']\niptables: {enable: true}\nntp: {enable: true, write-to-system: true}\n" +
		"dns: {enable: true, listen: '127.0.0.1:1053'}\nauthentication: ['fixture:example']\ntls: {certificate: cert.pem}\n" +
		"external-controller-pipe: test\nexternal-ui: custom\ngeo-auto-update: true\nrouting-mark: 4\n" +
		"proxy-providers: {x: {Type: http, URL: 'https://example.org/list', Path: rules/other}}\n" +
		"rule-providers: {x: {type: file, Path: profiles.json}}\n"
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
		} {
			if _, err := parse(invalid); !errors.Is(err, errInvalidProfiles) {
				t.Errorf("invalid origin (fd=%d): %q: %v", fd, invalid, err)
			}
		}
		for _, header := range []string{localSnapshot, subscriptionSnapshot} {
			cfg, err := parse(header + base + privileged)
			if err != nil {
				t.Fatalf("sanitized snapshot (fd=%d, %q): %v", fd, header, err)
			}
			if cfg.General.AllowLan || cfg.General.BindAddress != "*" || cfg.General.Port != 0 || len(cfg.Listeners) != 0 ||
				len(cfg.Tunnels) != 0 || cfg.DNS.Listen != "" || len(cfg.Users) != 0 ||
				(cfg.IPTables != nil && cfg.IPTables.Enable) || (cfg.NTP != nil && cfg.NTP.Enable) ||
				cfg.Controller.ExternalControllerPipe != "" || cfg.Controller.ExternalUI != "" || cfg.General.RoutingMark != 4 ||
				!cfg.General.GeoAutoUpdate {
				t.Fatalf("ignored fields survived (fd=%d, %q): %+v", fd, header, cfg.General)
			}
			if cfg.Providers["x"] == nil {
				t.Fatalf("safe HTTP provider dropped (fd=%d, %q)", fd, header)
			}
			if cfg.RuleProviders["x"] != nil {
				t.Fatalf("unsafe file provider survived (fd=%d, %q)", fd, header)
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

func TestMobileStabilizesTunFakeIPRange(t *testing.T) {
	home := t.TempDir()
	constant.SetHomeDir(home)
	constant.SetConfig(filepath.Join(home, "runtime.yaml"))
	data := []byte(subscriptionSnapshot + "mode: rule\nmixed-port: 7890\ndns: {enable: true, enhanced-mode: fake-ip, fake-ip-range: 28.0.0.1/8, nameserver: [223.5.5.5]}\nrules: ['MATCH,DIRECT']\n")
	cfg, err := ParseMobileConfig(data, "127.0.0.1:9090", "test", 42)
	if err != nil {
		t.Fatal(err)
	}
	if cfg.DNS.FakeIPRange.String() != "198.18.0.1/16" || cfg.General.Tun.Inet4Address[0].String() != "198.18.0.1/30" {
		t.Fatalf("unexpected mobile fake-ip/TUN: %s %v", cfg.DNS.FakeIPRange, cfg.General.Tun.Inet4Address)
	}
}

func TestMobileConfigGatesTunIPv6OnOuterIPv6(t *testing.T) {
	t.Setenv("SKIP_SYSTEM_IPV6_CHECK", "true")
	home := t.TempDir()
	constant.SetHomeDir(home)
	constant.SetConfig(filepath.Join(home, "runtime.yaml"))
	base := "mode: rule\nmixed-port: 7890\ndns: {enable: true, enhanced-mode: fake-ip, fake-ip-range: 198.18.0.1/16, nameserver: [223.5.5.5]}\nrules: ['MATCH,DIRECT']\n"
	fixed := config.DefaultRawConfig().Tun.Inet6Address
	for _, ipv6 := range []bool{true, false} {
		data := []byte(subscriptionSnapshot + "ipv6: " + fmt.Sprint(ipv6) +
			"\ntun: {inet6-address: [2001:db8::1/126]}\n" + base)
		cfg, err := ParseMobileConfig(data, "127.0.0.1:9090", "test", 42)
		if err != nil {
			t.Fatal(err)
		}
		if cfg.General.IPv6 != ipv6 {
			t.Fatalf("profile ipv6 setting was not preserved for ipv6=%t", ipv6)
		}
		if ipv6 {
			if !slices.Equal(cfg.General.Tun.Inet6Address, fixed) {
				t.Fatalf("ipv6-enabled VPN TUN lost IPv6 address: %v", cfg.General.Tun.Inet6Address)
			}
		} else if len(cfg.General.Tun.Inet6Address) != 0 {
			t.Fatalf("ipv6-disabled VPN TUN kept IPv6 address: %v", cfg.General.Tun.Inet6Address)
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
		if err := SelectMobileMixedPort(cfg); err != nil || cfg.General.MixedPort != port {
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
		if err := SelectMobileMixedPort(cfg); err != nil || cfg.General.MixedPort != custom {
			t.Fatalf("custom listener on %s:%d, selected %d: %v", host, custom, cfg.General.MixedPort, err)
		}
	}
}
