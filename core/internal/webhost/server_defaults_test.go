package webhost

import (
	"strings"
	"testing"

	"go.yaml.in/yaml/v3"
)

func decodeTopLevel(t *testing.T, raw []byte) map[string]any {
	t.Helper()
	var out map[string]any
	if err := yaml.Unmarshal(raw, &out); err != nil {
		t.Fatalf("invalid YAML: %v\n%s", err, raw)
	}
	return out
}

func TestEnsureWebDefaultsEnablesTunAndProcessLookup(t *testing.T) {
	legacy := []byte("mixed-port: 7890\nmode: rule\nrules:\n  - MATCH,DIRECT\n")
	merged := decodeTopLevel(t, ensureWebDefaults(legacy))
	tun, ok := merged["tun"].(map[string]any)
	if !ok {
		t.Fatalf("tun missing: %#v", merged)
	}
	if tun["enable"] != true || tun["stack"] != "mixed" || tun["auto-route"] != true || tun["auto-detect-interface"] != true {
		t.Fatalf("unexpected tun defaults: %#v", tun)
	}
	if merged["find-process-mode"] != "always" {
		t.Fatalf("find-process-mode = %#v", merged["find-process-mode"])
	}
	if merged["mixed-port"] != 7890 || merged["rules"] == nil {
		t.Fatalf("existing settings changed: %#v", merged)
	}
}

func TestEnsureWebDefaultsPreservesExplicitValues(t *testing.T) {
	raw := []byte("mixed-port: 7890\nfind-process-mode: strict\ntun:\n  enable: false\nrules: [MATCH,DIRECT]\n")
	merged := string(ensureWebDefaults(raw))
	if merged != string(raw) {
		t.Fatalf("explicit config changed:\n%s", merged)
	}
	parsed := decodeTopLevel(t, []byte(merged))
	if parsed["find-process-mode"] != "strict" || parsed["tun"].(map[string]any)["enable"] != false {
		t.Fatalf("explicit values lost: %#v", parsed)
	}
}

func TestDefaultWebConfigIncludesHostDefaults(t *testing.T) {
	parsed := decodeTopLevel(t, []byte(defaultWebConfig))
	if parsed["find-process-mode"] != "always" {
		t.Fatalf("find-process-mode = %#v", parsed["find-process-mode"])
	}
	tun := parsed["tun"].(map[string]any)
	if tun["enable"] != true || !strings.Contains(defaultWebConfig, "any:53") {
		t.Fatalf("default tun = %#v", tun)
	}
	if got := string(ensureWebDefaults([]byte(defaultWebConfig))); got != defaultWebConfig {
		t.Fatal("complete default config should not be modified")
	}
}
