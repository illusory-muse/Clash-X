package cxcore

import (
	"strings"
	"testing"
)

// Regression tests for the 2027-01-01 external review fixes.

func TestTunStartParamsCarryIPv6Pair(t *testing.T) {
	v4 := tunStartParams(7, false)
	if got := v4["address"].([]string); len(got) != 1 || got[0] != "198.18.0.1/30" {
		t.Fatalf("ipv4 address = %v", got)
	}
	if got := v4["dns"].([]string); len(got) != 1 || got[0] != "198.18.0.2" {
		t.Fatalf("ipv4 dns = %v", got)
	}
	v6 := tunStartParams(7, true)
	if got := v6["address"].([]string); len(got) != 2 || got[1] != "fdfe:dcba:9876::1/126" {
		t.Fatalf("ipv6 address = %v", got)
	}
	if got := v6["dns"].([]string); len(got) != 2 || got[1] != "fdfe:dcba:9876::2" {
		t.Fatalf("ipv6 dns = %v", got)
	}
}

func TestNetworkUpdateParamsInitialAndChange(t *testing.T) {
	initial := networkUpdateParams("192.168.1.1, 2001:db8::1", "wlan0|192.168.1.1", false)
	if initial["interfaceChanged"] != false {
		t.Fatalf("initial interfaceChanged = %v", initial["interfaceChanged"])
	}
	servers := initial["dnsServers"].([]string)
	if len(servers) != 2 || servers[0] != "192.168.1.1:53" || servers[1] != "[2001:db8::1]:53" {
		t.Fatalf("dnsServers = %v", servers)
	}
	if initial["defaultInterface"] != "wlan0" || initial["gateway"] != "192.168.1.1" {
		t.Fatalf("interface/gateway = %v/%v", initial["defaultInterface"], initial["gateway"])
	}
	change := networkUpdateParams("", "", true)
	if change["interfaceChanged"] != true {
		t.Fatalf("change interfaceChanged = %v", change["interfaceChanged"])
	}
	if _, ok := change["dnsServers"]; ok {
		t.Fatal("empty system DNS must not send dnsServers")
	}
}

func TestEnginePayloadAppendSystemBooleanSpellings(t *testing.T) {
	for _, spelling := range []string{"true", "True", "TRUE", "yes", "on"} {
		payload := []byte("mode: rule\ndns:\n  enable: true\n  append-system: " + spelling + "\n  nameserver: [1.1.1.1]\n")
		out, err := enginePayload(payload, t.TempDir(), "127.0.0.1:1", "s")
		if err != nil {
			t.Fatalf("%s: %v", spelling, err)
		}
		if !strings.Contains(string(out), "system://") {
			t.Fatalf("append-system: %s did not add system://:\n%s", spelling, out)
		}
		if strings.Contains(string(out), "append-system") {
			t.Fatalf("append-system: %s not removed:\n%s", spelling, out)
		}
	}
	out, err := enginePayload([]byte("mode: rule\ndns:\n  append-system: false\n"), t.TempDir(), "127.0.0.1:1", "s")
	if err != nil || strings.Contains(string(out), "system://") {
		t.Fatalf("append-system false: %v\n%s", err, out)
	}
}

func TestEnginePayloadRemoveAnchoredFieldKeepsAliases(t *testing.T) {
	// external-controller-tls is stripped by enginePayload; an alias to its
	// anchored value elsewhere must keep resolving after the removal.
	payload := []byte("mode: rule\nexternal-controller-tls: &tls 127.0.0.1:9443\nexperimental:\n  note: *tls\n")
	out, err := enginePayload(payload, t.TempDir(), "127.0.0.1:1", "s")
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(out), "external-controller-tls") {
		t.Fatalf("tls field not removed:\n%s", out)
	}
	if !strings.Contains(string(out), "127.0.0.1:9443") {
		t.Fatalf("anchored value lost:\n%s", out)
	}
	// The result must still decode as a runtime document.
	if _, err := decodeRuntime(out); err != nil {
		t.Fatalf("result does not decode: %v\n%s", err, out)
	}
}

func TestDecodeRuntimeIPv6(t *testing.T) {
	cfg, err := decodeRuntime([]byte("mode: rule\nipv6: true\n"))
	if err != nil || !cfg.IPv6 {
		t.Fatalf("ipv6 true: cfg=%+v err=%v", cfg, err)
	}
	cfg, err = decodeRuntime([]byte("mode: rule\n"))
	if err != nil || cfg.IPv6 {
		t.Fatalf("ipv6 absent: cfg=%+v err=%v", cfg, err)
	}
}

func TestPatchAppliedPayload(t *testing.T) {
	mode := "Global"
	port := 17891
	allowLan := true
	bind := "127.0.0.1"
	tunOn := true
	patch := RuntimePatch{Mode: &mode, MixedPort: &port, AllowLan: &allowLan, BindAddress: &bind}
	patch.Tun = &struct {
		Enable *bool `json:"enable"`
	}{Enable: &tunOn}
	out, err := patch.appliedPayload([]byte("mode: rule\nmixed-port: 17890\ntun: {enable: false, stack: mixed}\nproxies: []\n"))
	if err != nil {
		t.Fatal(err)
	}
	cfg, err := decodeRuntime(out)
	if err != nil {
		t.Fatalf("patched payload does not decode: %v\n%s", err, out)
	}
	if cfg.Mode != "global" || cfg.MixedPort != port || !cfg.AllowLan || cfg.BindAddress != bind || !cfg.Tun.Enable {
		t.Fatalf("patch not folded into payload: %+v\n%s", cfg, out)
	}
	if !strings.Contains(string(out), "stack: mixed") {
		t.Fatalf("unrelated tun keys lost:\n%s", out)
	}
	// No tun mapping yet: one is created rather than dropping the patch.
	out, err = patch.appliedPayload([]byte("mode: rule\n"))
	if err != nil {
		t.Fatal(err)
	}
	if cfg, err = decodeRuntime(out); err != nil || !cfg.Tun.Enable {
		t.Fatalf("tun patch without mapping: cfg=%+v err=%v\n%s", cfg, err, out)
	}
}
