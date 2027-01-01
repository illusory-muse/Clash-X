package cxcore

import (
	"bytes"
	"crypto/md5"
	"encoding/hex"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"

	"go.yaml.in/yaml/v3"

	"clashx/core/internal/policy"
	"clashx/core/internal/storage"
)

// The host parses only the fields it must enforce or report. The full
// document is concord's to validate; unknown keys pass through untouched.
type RuntimeConfig struct {
	Payload []byte

	Mode         string   `yaml:"mode"`
	IPv6         bool     `yaml:"ipv6"`
	MixedPort    int      `yaml:"mixed-port"`
	Port         int      `yaml:"port"`
	SocksPort    int      `yaml:"socks-port"`
	RedirPort    int      `yaml:"redir-port"`
	TProxyPort   int      `yaml:"tproxy-port"`
	AllowLan     bool     `yaml:"allow-lan"`
	BindAddress  string   `yaml:"bind-address"`
	Auth         []string `yaml:"authentication"`
	SkipAuth     []string `yaml:"skip-auth-prefixes"`
	UnifiedDelay bool     `yaml:"unified-delay"`

	InterfaceName                 string `yaml:"interface-name"`
	RoutingMark                   int    `yaml:"routing-mark"`
	GeoAutoUpdate                 bool   `yaml:"geo-auto-update"`
	ExternalUI                    string `yaml:"external-ui"`
	ExternalUIName                string `yaml:"external-ui-name"`
	ExternalUIURL                 string `yaml:"external-ui-url"`
	ExternalController            string `yaml:"external-controller"`
	ExternalControllerTLS         string `yaml:"external-controller-tls"`
	ExternalControllerUnix        string `yaml:"external-controller-unix"`
	ExternalControllerPipe        string `yaml:"external-controller-pipe"`
	ExternalControllerRoutingMark int    `yaml:"external-controller-routing-mark"`
	ExternalDohServer             string `yaml:"external-doh-server"`
	Secret                        string `yaml:"secret"`

	ShadowSocksConfig string           `yaml:"ss-config"`
	VmessConfig       string           `yaml:"vmess-config"`
	Listeners         []map[string]any `yaml:"listeners"`
	Tunnels           []map[string]any `yaml:"tunnels"`
	TuicServer        struct {
		Enable bool `yaml:"enable"`
	} `yaml:"tuic-server"`
	IPTables struct {
		Enable bool `yaml:"enable"`
	} `yaml:"iptables"`
	NTP struct {
		Enable        bool `yaml:"enable"`
		WriteToSystem bool `yaml:"write-to-system"`
	} `yaml:"ntp"`
	Tun struct {
		Enable         bool     `yaml:"enable"`
		Stack          string   `yaml:"stack"`
		DNSHijack      []string `yaml:"dns-hijack"`
		FileDescriptor int      `yaml:"file-descriptor"`
	} `yaml:"tun"`
	DNS struct {
		Enable bool   `yaml:"enable"`
		Listen string `yaml:"listen"`
	} `yaml:"dns"`

	Rules         []string                  `yaml:"rules"`
	ProxyGroups   []map[string]any          `yaml:"proxy-groups"`
	ProxyProvider map[string]map[string]any `yaml:"proxy-providers"`
	RuleProvider  map[string]map[string]any `yaml:"rule-providers"`

	// Presence checks for sections a subscription must not set at all.
	GeoXURLPresent bool     `yaml:"-"`
	TLSPresent     bool     `yaml:"-"`
	CorsPresent    bool     `yaml:"-"`
	TunKeys        []string `yaml:"-"`
}

func (c *RuntimeConfig) clone() *RuntimeConfig {
	next := *c
	return &next
}

// ReadRuntimeFile applies the controller's size limit before parsing startup YAML.
func ReadRuntimeFile(name string) ([]byte, error) {
	return storage.ReadStartup(name, maxControllerBody, false)
}

// ReadControllerTicket reads the desktop launcher's private credential file.
func ReadControllerTicket(name string) ([]byte, error) {
	return storage.ReadStartup(name, 512, true)
}

func singleRuntimeDocument(payload []byte) (*yaml.Node, bool) {
	var doc yaml.Node
	dec := yaml.NewDecoder(bytes.NewReader(payload))
	if dec.Decode(&doc) != nil || len(doc.Content) != 1 || doc.Content[0].Kind != yaml.MappingNode || len(doc.Content[0].Content) == 0 || dec.Decode(new(yaml.Node)) != io.EOF {
		return nil, false
	}
	return &doc, true
}

func decodeRuntime(payload []byte) (*RuntimeConfig, error) {
	if len(payload) > maxControllerBody {
		return nil, errProfilesTooLarge
	}
	doc, ok := singleRuntimeDocument(payload)
	if !ok {
		return nil, errInvalidProfiles
	}
	cfg := &RuntimeConfig{Payload: payload, Mode: "rule"}
	if doc.Decode(cfg) != nil {
		return nil, errInvalidProfiles
	}
	cfg.Mode = strings.ToLower(strings.TrimSpace(cfg.Mode))
	if cfg.Mode == "" {
		cfg.Mode = "rule"
	}
	root := doc.Content[0]
	cfg.GeoXURLPresent = yamlField(root, "geox-url") != nil
	cfg.TLSPresent = yamlField(root, "tls") != nil
	cfg.CorsPresent = yamlField(root, "external-controller-cors") != nil
	if tun := yamlField(root, "tun"); tun != nil && tun.Kind == yaml.MappingNode {
		for i := 0; i+1 < len(tun.Content); i += 2 {
			cfg.TunKeys = append(cfg.TunKeys, strings.ToLower(tun.Content[i].Value))
		}
	}
	cfg.ProxyGroups = sanitizeGroupFallbacks(cfg.ProxyGroups)
	return cfg, nil
}

func parseRuntime(payload []byte, home string) (*RuntimeConfig, error) {
	cfg, err := decodeRuntime(payload)
	if err != nil {
		return nil, err
	}
	if err := validateRuntime(cfg, home); err != nil {
		return nil, err
	}
	return cfg, nil
}

func validateRuntime(cfg *RuntimeConfig, home string) error {
	// Either a path or just a name enables a synchronous UI installer.
	if cfg.IPTables.Enable || cfg.Tun.FileDescriptor != 0 || cfg.NTP.WriteToSystem || cfg.ExternalUI != "" || cfg.ExternalUIName != "" {
		return errInvalidProfiles
	}
	for _, inbound := range cfg.Listeners {
		for key, value := range inbound {
			if strings.EqualFold(key, "file-descriptor") || (strings.EqualFold(key, "type") && strings.EqualFold(asText(value), "tun")) {
				return errInvalidProfiles
			}
		}
	}
	if !validProviderPaths(home, "proxies", cfg.ProxyProvider) || !validProviderPaths(home, "rules", cfg.RuleProvider) {
		return errInvalidProfiles
	}
	return nil
}

func validProviderPaths(home, dir string, providers map[string]map[string]any) bool {
	for _, provider := range providers {
		source, ok := policy.ParseProviderSource(provider)
		if !ok {
			return false
		}
		name := source.Path
		if source.Kind == "http" && name == "" {
			// Concord caches an unnamed HTTP provider under a hashed name
			// inside the home directory, as Mihomo did.
			sum := md5.Sum([]byte(source.URL))
			name = filepath.Join(dir, hex.EncodeToString(sum[:]))
		}
		if !safeProviderPath(home, name) {
			return false
		}
	}
	return true
}

// The engine may write provider caches on apply and later on a timer. Never
// let a supplied path become a second writer to the store or escape the root.
func safeProviderPath(home, name string) bool {
	if name == "" {
		return true
	}
	if filepath.IsAbs(name) {
		if name != filepath.Clean(name) {
			return false // a symlink followed by .. need not resolve lexically
		}
		rel, err := filepath.Rel(home, name)
		if err != nil {
			return false
		}
		name = rel
	}
	name = filepath.Clean(name)
	if !filepath.IsLocal(name) || name == "." {
		return false
	}
	if hostConfigPath != "" && strings.EqualFold(filepath.Join(home, name), hostConfigPath) {
		return false
	}
	leaf := name
	for name != "." {
		if runtime.GOOS == "windows" && strings.TrimRight(name, " .") != name {
			return false // Win32 may normalize these aliases to a reserved name.
		}
		lower := strings.ToLower(name)
		if strings.HasPrefix(lower, ".control-") || strings.HasPrefix(lower, ".core-log-") || strings.HasPrefix(lower, ".cx-") {
			return false
		}
		switch lower {
		case ProfilesFile, "config.yaml", "active.yaml", "runtime.yaml", "runtime-local.yaml", "runtime-elevated.yaml", "core.log", "cache.db", "cache.dat", ".cache",
			"geosite.dat", "geoip.dat", "geoip.metadb", "geoip.db", "country.mmdb", "asn.mmdb", "bundlemrs.7z":
			return false
		}
		info, err := os.Lstat(filepath.Join(home, name))
		if err == nil {
			if name == leaf && !info.Mode().IsRegular() || name != leaf && !info.IsDir() {
				return false
			}
		} else if !os.IsNotExist(err) {
			return false
		}
		name = filepath.Dir(name)
	}
	return true
}

// enginePayload rewrites the document the engine actually runs: the host
// owns the controller endpoint and secret, concord no longer reads
// dns.append-system (translated to a system:// nameserver), and relative
// provider paths are made absolute under the host home because concord
// runs with its own home subdirectory (it persists the applied config
// as <home>/config.yaml, which must not clobber the host's files).
func enginePayload(payload []byte, home, controller, secret string) ([]byte, error) {
	var doc yaml.Node
	if yaml.Unmarshal(payload, &doc) != nil || len(doc.Content) != 1 || doc.Content[0].Kind != yaml.MappingNode {
		return nil, errInvalidProfiles
	}
	root := doc.Content[0]
	if yamlField(root, "ipv6") == nil {
		// Clash-X profiles default to IPv4-only; concord's own default
		// is IPv6 on. Normalize at the runtime boundary.
		setYAMLField(&doc, root, "ipv6", &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!bool", Value: "false"})
	}
	setYAMLField(&doc, root, "external-controller", &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!str", Value: controller})
	setYAMLField(&doc, root, "secret", &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!str", Value: secret})
	for _, key := range []string{"external-controller-tls", "external-controller-unix", "external-controller-pipe"} {
		removeYAMLField(&doc, root, key)
	}
	if dns := yamlField(root, "dns"); dns != nil && dns.Kind == yaml.MappingNode {
		if appendSystem := yamlField(dns, "append-system"); appendSystem != nil {
			removeYAMLField(&doc, dns, "append-system")
			var enabled bool
			if appendSystem.Decode(&enabled) == nil && enabled {
				servers := yamlField(dns, "nameserver")
				if servers == nil || servers.Kind != yaml.SequenceNode {
					servers = &yaml.Node{Kind: yaml.SequenceNode, Tag: "!!seq"}
					setYAMLField(&doc, dns, "nameserver", servers)
				}
				servers.Content = append(servers.Content, &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!str", Value: "system://"})
			}
		}
	}
	for _, key := range []string{"proxy-providers", "rule-providers"} {
		providers := yamlField(root, key)
		if providers == nil || providers.Kind != yaml.MappingNode {
			continue
		}
		for i := 1; i < len(providers.Content); i += 2 {
			provider := providers.Content[i]
			if provider.Kind != yaml.MappingNode {
				continue
			}
			if path := yamlField(provider, "path"); path != nil &&
				path.Value != "" && !filepath.IsAbs(path.Value) {
				path.Value = filepath.Join(home, path.Value)
			}
		}
	}
	return yaml.Marshal(&doc)
}

// removeYAMLField drops a key, first moving any anchor on its value to the
// first alias use (as setYAMLField does) so references keep resolving.
func removeYAMLField(doc, root *yaml.Node, key string) {
	for i := 0; i+1 < len(root.Content); i += 2 {
		if root.Content[i].Value == key {
			if old := root.Content[i+1]; old.Anchor != "" {
				moveAnchorToFirstUse(doc, old)
			}
			root.Content = append(root.Content[:i], root.Content[i+2:]...)
			return
		}
	}
}

// rewriteMixedPort sets the mixed listener port in an engine document.
func rewriteMixedPort(payload []byte, port int) ([]byte, error) {
	var doc yaml.Node
	if yaml.Unmarshal(payload, &doc) != nil || len(doc.Content) != 1 || doc.Content[0].Kind != yaml.MappingNode {
		return nil, errInvalidProfiles
	}
	setYAMLField(&doc, doc.Content[0], "mixed-port",
		&yaml.Node{Kind: yaml.ScalarNode, Tag: "!!int", Value: strconv.Itoa(port)})
	return yaml.Marshal(&doc)
}

// appliedPayload folds a RuntimePatch into the payload document itself.
// appliedTo only updates the struct fields; a restart from lastCfg (Patch
// self-heal after a crash, or the on-disk runtime) would otherwise run
// the pre-patch mode/tun/mixed-port while the host reports the new ones.
func (p RuntimePatch) appliedPayload(payload []byte) ([]byte, error) {
	var doc yaml.Node
	if yaml.Unmarshal(payload, &doc) != nil || len(doc.Content) != 1 || doc.Content[0].Kind != yaml.MappingNode {
		return nil, errInvalidProfiles
	}
	root := doc.Content[0]
	scalar := func(tag, value string) *yaml.Node {
		return &yaml.Node{Kind: yaml.ScalarNode, Tag: tag, Value: value}
	}
	if p.Mode != nil {
		setYAMLField(&doc, root, "mode", scalar("!!str", strings.ToLower(*p.Mode)))
	}
	if p.Tun != nil {
		tun := yamlField(root, "tun")
		if tun == nil || tun.Kind != yaml.MappingNode {
			tun = &yaml.Node{Kind: yaml.MappingNode, Tag: "!!map"}
			setYAMLField(&doc, root, "tun", tun)
		}
		setYAMLField(&doc, tun, "enable", scalar("!!bool", strconv.FormatBool(*p.Tun.Enable)))
	}
	if p.MixedPort != nil {
		setYAMLField(&doc, root, "mixed-port", scalar("!!int", strconv.Itoa(*p.MixedPort)))
	}
	if p.AllowLan != nil {
		setYAMLField(&doc, root, "allow-lan", scalar("!!bool", strconv.FormatBool(*p.AllowLan)))
	}
	if p.BindAddress != nil {
		setYAMLField(&doc, root, "bind-address", scalar("!!str", *p.BindAddress))
	}
	return yaml.Marshal(&doc)
}
