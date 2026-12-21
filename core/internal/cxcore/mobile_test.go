package cxcore

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/listener"
)

func TestMobileConfigUsesOnlyCurrentDescriptor(t *testing.T) {
	home := t.TempDir()
	constant.SetHomeDir(home)
	constant.SetConfig(filepath.Join(home, "runtime.yaml"))
	data := []byte(`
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
	for _, data := range []string{"", "  ", "# not a config\n", "null", "~", "{}", "[]", "rules: ["} {
		if _, err := ParseMobileConfig([]byte(data), "127.0.0.1:9090", "test", 0); err == nil {
			t.Errorf("accepted %q", data)
		}
	}
}

func TestMobileTunFailureIsReportedAndLocalCoreCanRecover(t *testing.T) {
	home := t.TempDir()
	constant.SetHomeDir(home)
	constant.SetConfig(filepath.Join(home, "runtime.yaml"))
	t.Cleanup(StopAll)
	data := []byte("mode: rule\nrules: [\"MATCH,DIRECT\"]\n")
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
	local.General.MixedPort = freePort(t)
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
