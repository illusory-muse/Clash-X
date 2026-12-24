//go:build cx_fake

package cxcore

import (
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func mobileSnapshot(local bool, yaml string) []byte {
	if local {
		return []byte(localSnapshot + yaml)
	}
	return []byte(subscriptionSnapshot + yaml)
}

func TestMobileSnapshotSource(t *testing.T) {
	SetHome(t.TempDir())
	if _, err := parseMobileConfig([]byte("mode: rule\n"), "127.0.0.1:9090", "s", 0); err == nil {
		t.Fatal("unframed snapshot accepted")
	}
	if _, err := parseMobileConfig(mobileSnapshot(true, "mode: rule\n"), "127.0.0.1:9090", "s", 0); err != nil {
		t.Fatal(err)
	}
	// A subscription snapshot may not request host privileges.
	if _, err := parseMobileConfig(mobileSnapshot(false, "allow-lan: true\nmode: rule\n"), "127.0.0.1:9090", "s", 0); err == nil {
		t.Fatal("subscription with allow-lan accepted")
	}
	if _, err := parseMobileConfig(mobileSnapshot(false, "mode: rule\n"), "127.0.0.1:9090", "s", 0); err != nil {
		t.Fatal(err)
	}
}

func TestMobileRejectsEmptyAndNonMappingConfig(t *testing.T) {
	SetHome(t.TempDir())
	for _, yaml := range []string{"", "- just\n- a\n- list\n", "bad: [\n"} {
		if _, err := parseMobileConfig(mobileSnapshot(true, yaml), "127.0.0.1:9090", "s", 0); err == nil {
			t.Fatalf("accepted %q", yaml)
		}
	}
}

func TestMobileStartReselectsPortOnlyOnNewEngine(t *testing.T) {
	restore := SetEngineFactory(FakeEngineFactory())
	defer restore()
	home := t.TempDir()
	SetHome(home)
	t.Cleanup(StopAll)
	occupied, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer occupied.Close()
	requested := occupied.Addr().(*net.TCPAddr).Port
	ctrl := fmt.Sprintf("127.0.0.1:%d", freePort(t, requested))
	yaml := fmt.Sprintf("mixed-port: %d\nmode: rule\nrules: [\"MATCH,DIRECT\"]\n", requested)
	mobile, err := parseMobileConfig(mobileSnapshot(true, yaml), ctrl, "test-secret", 0)
	if err != nil {
		t.Fatal(err)
	}
	if err := SelectMobileMixedPort(mobile); err != nil {
		t.Fatal(err)
	}
	if mobile.MixedPort() == requested {
		t.Fatal("occupied mixed port was not reselected")
	}
	if err := ApplyMobileConfig(mobile, nil); err != nil {
		t.Fatal(err)
	}
	actual := mobile.MixedPort()
	dialMixed(t, actual)

	// Reload keeps the live endpoint even if the YAML asks for another port.
	path := filepath.Join(home, "runtime.yaml")
	reload := mobileSnapshot(true, fmt.Sprintf("mixed-port: %d\nmode: direct\nrules: [\"MATCH,DIRECT\"]\n", freePort(t)))
	if err := os.WriteFile(path, reload, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := ReloadMobileConfig(path); err != nil {
		t.Fatal(err)
	}
	if currentController.runtime.active.MixedPort != actual ||
		currentController.runtime.active.Mode != "direct" {
		t.Fatalf("reload moved endpoint or lost mode: %+v", currentController.runtime.active)
	}
	dialMixed(t, actual)

	// A rejected reload keeps the previous configuration authoritative.
	rejected := mobileSnapshot(true, "mixed-port: 7890\n# reject-me\nrules: [\"MATCH,DIRECT\"]\n")
	if err := os.WriteFile(path, rejected, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := ReloadMobileConfig(path); err != ErrMobileReloadRejected {
		t.Fatalf("rejected reload: %v", err)
	}
	if currentController.runtime.active.Mode != "direct" {
		t.Fatal("rejected reload replaced the active configuration")
	}
	if !strings.Contains(string(currentController.runtime.active.Payload), "mode: direct") {
		t.Fatal("active payload changed after rejected reload")
	}
}
