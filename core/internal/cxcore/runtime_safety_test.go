package cxcore

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/log"

	"clashx/core/internal/storage"
)

// Fields omitted by the Flutter runtime generator rely on these Mihomo
// defaults. Review changes here before upgrading the engine.
func TestNativeRuntimeDefaults(t *testing.T) {
	raw, err := decodeRuntime([]byte(`
mode: rule
mixed-port: 7890
ipv6: false
tun: {enable: true, stack: mixed, dns-hijack: ['any:53']}
dns: {enable: true, enhanced-mode: fake-ip}
`))
	if err != nil {
		t.Fatal(err)
	}
	if raw.AllowLan || raw.UnifiedDelay || raw.LogLevel != log.INFO {
		t.Errorf("unexpected defaults: LAN=%t unified-delay=%t log-level=%v", raw.AllowLan, raw.UnifiedDelay, raw.LogLevel)
	}
	if !raw.Tun.AutoRoute || !raw.Tun.AutoDetectInterface || raw.DNS.IPv6 || raw.DNS.FakeIPRange != "198.18.0.1/16" {
		t.Fatal("unexpected native TUN or DNS defaults")
	}
}

func TestRuntimeStabilizesFakeIPRange(t *testing.T) {
	const dns = "dns: {enable: true, enhanced-mode: fake-ip, fake-ip-range: 28.0.0.1/8, nameserver: [223.5.5.5]}\nrules: ['MATCH,DIRECT']\n"
	for _, tc := range []struct{ name, yaml string }{
		{"tun enabled", "mode: rule\nmixed-port: 7890\ntun: {enable: true}\n" + dns},
		{"tun disabled", "mode: rule\nmixed-port: 7890\ntun: {enable: false}\n" + dns},
		{"dns disabled", "mode: rule\nmixed-port: 7890\ntun: {enable: false}\ndns: {enable: false, fake-ip-range: 28.0.0.1/8}\nrules: ['MATCH,DIRECT']\n"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			raw, err := decodeRuntime([]byte(tc.yaml))
			if err != nil {
				t.Fatal(err)
			}
			cfg, err := parseDecodedRuntime(raw)
			if err != nil {
				t.Fatal(err)
			}
			if got := cfg.DNS.FakeIPRange.String(); got != "198.18.0.1/16" {
				t.Fatalf("fake-ip-range = %q, want 198.18.0.1/16", got)
			}
			if got := cfg.General.Tun.Inet4Address[0].String(); got != "198.18.0.1/30" {
				t.Fatalf("TUN address = %q, want 198.18.0.1/30", got)
			}
		})
	}
}

func TestRuntimeStabilizesTunIPv6Address(t *testing.T) {
	t.Setenv("SKIP_SYSTEM_IPV6_CHECK", "true")
	const base = "mode: rule\nmixed-port: 7890\ntun: {enable: true, stack: mixed, dns-hijack: ['any:53']}\ndns: {enable: true, enhanced-mode: fake-ip, fake-ip-range: 198.18.0.1/16, nameserver: [223.5.5.5]}\nrules: ['MATCH,DIRECT']\n"
	parse := func(ipv6 bool) *config.Config {
		t.Helper()
		prefix := "ipv6: false\n"
		if ipv6 {
			prefix = "ipv6: true\n"
		}
		raw, err := decodeRuntime([]byte(prefix + base))
		if err != nil {
			t.Fatal(err)
		}
		cfg, err := parseDecodedRuntime(raw)
		if err != nil {
			t.Fatal(err)
		}
		return cfg
	}
	enabled, disabled := parse(true), parse(false)
	if !enabled.General.IPv6 || disabled.General.IPv6 {
		t.Fatal("profile ipv6 setting was not preserved")
	}
	if len(enabled.General.Tun.Inet6Address) == 0 {
		t.Fatal("TUN IPv6 address missing for an ipv6-enabled profile")
	}
	if len(disabled.General.Tun.Inet6Address) == 0 || !enabled.General.Tun.Equal(disabled.General.Tun) {
		t.Fatal("TUN interface changed with the ipv6 policy")
	}
	custom := "ipv6: true\n" + strings.Replace(base,
		"tun: {enable: true, stack: mixed, dns-hijack: ['any:53']}",
		"tun: {enable: true, stack: mixed, dns-hijack: ['any:53'], inet6-address: [2001:db8::1/126]}", 1)
	raw, err := decodeRuntime([]byte(custom))
	if err != nil {
		t.Fatal(err)
	}
	explicit, err := parseDecodedRuntime(raw)
	if err != nil {
		t.Fatal(err)
	}
	if !enabled.General.Tun.Equal(explicit.General.Tun) {
		t.Fatal("explicit inet6-address changed the TUN interface address")
	}
	offRaw, err := decodeRuntime([]byte("ipv6: false\n" + strings.Replace(base, "tun: {enable: true,", "tun: {enable: false,", 1)))
	if err != nil {
		t.Fatal(err)
	}
	off, err := parseDecodedRuntime(offRaw)
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(off.General.Tun.Inet6Address, disabled.General.Tun.Inet6Address) {
		t.Fatalf("disabled TUN lost fixed IPv6 address: %v", off.General.Tun.Inet6Address)
	}
}

func TestRuntimeNormalizesIPv6Policy(t *testing.T) {
	for _, tc := range []struct {
		name string
		yaml string
		ipv6 bool
		rule []string
	}{
		{
			name: "disabled overrides DNS IPv6 and keeps an existing block rule once",
			yaml: "ipv6: false\ndns: {enable: true, ipv6: true, nameserver: [223.5.5.5]}\nrules: ['IP-CIDR6,::/0,REJECT,no-resolve', 'MATCH,DIRECT']\n",
			rule: []string{ipv6BlockRule, "MATCH,DIRECT"},
		},
		{
			name: "enabled overrides DNS IPv6 without injecting a block rule",
			yaml: "ipv6: true\ndns: {enable: true, ipv6: false, nameserver: [223.5.5.5]}\nrules: ['MATCH,DIRECT']\n",
			ipv6: true,
			rule: []string{"MATCH,DIRECT"},
		},
		{
			name: "disabled without rules",
			yaml: "ipv6: false\n",
			rule: []string{ipv6BlockRule},
		},
		{
			name: "disabled prepends the canonical rule before a case variant",
			yaml: "ipv6: false\nrules: ['IP-CIDR6,::/0,REJECT,NO-RESOLVE', 'MATCH,DIRECT']\n",
			rule: []string{ipv6BlockRule, "IP-CIDR6,::/0,REJECT,NO-RESOLVE", "MATCH,DIRECT"},
		},
		{
			name: "missing ipv6 defaults to IPv4-only",
			yaml: "mode: rule\ndns: {enable: true, ipv6: true, nameserver: [223.5.5.5]}\nrules: ['MATCH,DIRECT']\n",
			rule: []string{ipv6BlockRule, "MATCH,DIRECT"},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			raw, err := decodeRuntime([]byte(tc.yaml))
			if err != nil {
				t.Fatal(err)
			}
			cfg, err := parseDecodedRuntime(raw)
			if err != nil {
				t.Fatal(err)
			}
			if raw.DNS.IPv6 != tc.ipv6 || cfg.DNS.IPv6 != tc.ipv6 {
				t.Fatalf("DNS IPv6 = raw %t cfg %t, want %t", raw.DNS.IPv6, cfg.DNS.IPv6, tc.ipv6)
			}
			if !slices.Equal(raw.Rule, tc.rule) {
				t.Fatalf("rules = %v, want %v", raw.Rule, tc.rule)
			}
		})
	}
}

func TestStartupFileIdentityAndBounds(t *testing.T) {
	home := t.TempDir()
	name := filepath.Join(home, "profile.yaml")
	if err := os.WriteFile(name, []byte("mode: rule"), 0o600); err != nil {
		t.Fatal(err)
	}
	if data, err := ReadRuntimeFile(name); err != nil || string(data) != "mode: rule" {
		t.Fatalf("regular startup file: %v", err)
	}
	root, err := os.OpenRoot(home)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	before, err := root.Lstat("profile.yaml")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(name, name+".old"); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(name, []byte("mode: rule"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := storage.ReadRegular(root, "profile.yaml", before, maxControllerBody, false); err == nil {
		t.Fatal("read a different file than the one checked")
	}
	if err := os.Truncate(name, maxControllerBody+1); err != nil {
		t.Fatal(err)
	}
	if _, err := ReadRuntimeFile(name); err == nil {
		t.Fatal("accepted oversized startup YAML")
	}
	if _, err := ReadRuntimeFile(home); err == nil {
		t.Fatal("accepted a directory as YAML")
	}
	if err := os.Symlink(name+".old", name+".link"); err == nil {
		if _, err := ReadRuntimeFile(name + ".link"); err == nil {
			t.Fatal("accepted a symlink as YAML")
		}
	}
}

func TestRuntimeIgnoresExternalUIAndSanitizesProviderPaths(t *testing.T) {
	home := t.TempDir()
	oldHome, oldConfig := C.Path.HomeDir(), C.Path.Config()
	C.SetHomeDir(home)
	C.SetConfig(filepath.Join(home, "custom.yaml"))
	t.Cleanup(func() { C.SetHomeDir(oldHome); C.SetConfig(oldConfig) })
	for _, data := range []string{
		"external-ui: ui",
		"external-ui-name: dashboard",
		"<<: {external-ui-name: dashboard}",
		"external-ui-url: https://ui.example/download",
	} {
		raw, err := decodeRuntime([]byte(data))
		if err != nil || validateRuntime(raw, home) != nil {
			t.Errorf("external UI policy: %s, decode error %v", data, err)
		}
		if raw.ExternalUI != "" || raw.ExternalUIName != "" || raw.ExternalUIURL != "" {
			t.Errorf("external UI fields survived: %s", data)
		}
	}
	for _, path := range []string{"GeoSite.dat", "GeoIP.dat", "GEOIP.metadb", "Country.mmdb", "geoip.db", "ASN.mmdb", "BundleMRS.7z", "cache.db", "./custom.yaml", "profiles.json", ".control-test/credential", ".cx-test.tmp"} {
		for _, key := range []string{"proxy-providers", "rule-providers"} {
			raw, err := decodeRuntime([]byte(key + ": {a: {type: http, url: 'https://provider.example/list', PATH: '" + path + "'}}"))
			if err != nil || validateRuntime(raw, home) != nil {
				t.Errorf("%s sanitized %s failed: %v", key, path, err)
				continue
			}
			for field := range raw.ProxyProvider["a"] {
				if strings.EqualFold(field, "path") {
					t.Errorf("%s kept HTTP cache path %s", key, path)
				}
			}
			for field := range raw.RuleProvider["a"] {
				if strings.EqualFold(field, "path") {
					t.Errorf("%s kept HTTP cache path %s", key, path)
				}
			}
			fileRaw, err := decodeRuntime([]byte(key + ": {a: {type: file, path: '" + path + "'}}"))
			if err != nil || validateRuntime(fileRaw, home) != nil {
				t.Errorf("%s file provider %s failed: %v", key, path, err)
				continue
			}
			if _, ok := fileRaw.ProxyProvider["a"]; ok {
				t.Errorf("%s kept unsafe file provider %s", key, path)
			}
			if _, ok := fileRaw.RuleProvider["a"]; ok {
				t.Errorf("%s kept unsafe file provider %s", key, path)
			}
		}
	}
	// A trusted local mirror and LAN config are not rejected by the native
	// runtime; the Flutter builder forces allow-lan false for all profiles.
	local, err := decodeRuntime([]byte("allow-lan: true\ngeox-url: {geoip: 'https://mirror.example/db'}\nrule-providers: {ok: {type: http, url: 'http://rules.lan/list', path: rules/local.yaml}}"))
	if err != nil || validateRuntime(local, home) != nil {
		t.Fatal("blocked explicit local settings")
	}
	const provider = "https://provider.example/list"
	raw, err := decodeRuntime([]byte("proxy-providers: {a: {type: http, url: '" + provider + "'}}"))
	if err != nil || validateRuntime(raw, home) != nil || !safeProviderPath(home, "./rules/GeoSite.dat") {
		t.Fatal("ordinary caches or nested, non-managed files rejected")
	}
	if err := os.Mkdir(filepath.Join(home, "proxies"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(home, "GeoSite.dat"), C.Path.GetPathByHash("proxies", provider)); err == nil {
		if validateRuntime(raw, home) == nil {
			t.Fatal("automatic provider cache followed a link")
		}
	}
}

func TestWebRestartRejectsUnreadableSavedRuntime(t *testing.T) {
	s := WebProfiles{home: t.TempDir()}
	s.state.Runtime = "rules: ["
	if err := s.Start(nil, "127.0.0.1:0", "test"); err == nil {
		t.Fatal("unreadable saved runtime reached controller startup")
	}
}

func TestDecodeRuntimeSanitizesProvidersAndFallbacks(t *testing.T) {
	raw, err := decodeRuntime([]byte(`
geox-url: {asn: 'https://geo.example/db'}
proxy-providers:
  safe: {type: http, url: 'https://provider.example/list', Path: local.yaml}
  unsafe: {type: file, path: profiles.json}
proxy-groups:
  - {name: G, type: select, empty-fallback: REJECT, Empty-Fallback: DIRECT}
`))
	if err != nil {
		t.Fatal(err)
	}
	if raw.GeoXUrl.ASN != "https://geo.example/db" {
		t.Fatal("kept Mihomo advanced field was dropped")
	}
	if _, ok := raw.ProxyProvider["safe"]; !ok {
		t.Fatal("safe HTTP provider dropped")
	}
	for field := range raw.ProxyProvider["safe"] {
		if strings.EqualFold(field, "path") {
			t.Fatal("HTTP provider cache path survived")
		}
	}
	if _, ok := raw.ProxyProvider["unsafe"]; ok {
		t.Fatal("unsafe file provider survived")
	}
	if len(raw.ProxyGroup) != 1 || len(raw.ProxyGroup[0]) == 0 {
		t.Fatalf("unexpected groups: %v", raw.ProxyGroup)
	}
	count := 0
	for key := range raw.ProxyGroup[0] {
		if strings.EqualFold(key, "empty-fallback") {
			count++
		}
	}
	if count != 1 {
		t.Fatalf("duplicate empty-fallback survived: %v", raw.ProxyGroup[0])
	}
}
