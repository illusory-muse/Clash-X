package cxcore

import (
	"fmt"
	"net"
	"path/filepath"
	"testing"
	"time"

	"github.com/metacubex/mihomo/constant"
)

func TestMixedListenerConflictAndRecovery(t *testing.T) {
	for _, mobile := range []bool{false, true} {
		for _, proto := range []string{"tcp", "udp"} {
			t.Run(fmt.Sprintf("mobile=%v/%s", mobile, proto), func(t *testing.T) {
				home := t.TempDir()
				constant.SetHomeDir(home)
				constant.SetConfig(filepath.Join(home, "runtime.yaml"))
				t.Cleanup(StopAll)
				tcp, err := net.Listen("tcp4", "127.0.0.1:0")
				if err != nil {
					t.Fatal(err)
				}
				defer tcp.Close()
				address := tcp.Addr().String()
				mixedPort := tcp.Addr().(*net.TCPAddr).Port
				ctrlPort := freePort(t)
				ctrl := fmt.Sprintf("127.0.0.1:%d", ctrlPort)
				release := tcp.Close
				if proto == "udp" {
					udp, err := net.ListenPacket("udp4", address)
					if err != nil {
						t.Fatal(err)
					}
					defer udp.Close()
					release = udp.Close
					_ = tcp.Close()
				}
				data := []byte(fmt.Sprintf("mixed-port: %d\nallow-lan: false\nrules: [\"MATCH,DIRECT\"]\n", mixedPort))
				start := func() error {
					if !mobile {
						return Start(data, ctrl, "test")
					}
					cfg, err := ParseMobileConfig(data, ctrl, "test", 0)
					if err != nil {
						t.Fatal(err)
					}
					return ApplyMobileConfig(cfg, nil)
				}
				if err := start(); err == nil {
					t.Fatalf("reported success while %s port was occupied", proto)
				}
				if currentController != nil {
					t.Fatal("failed startup retained a controller")
				}
				if err := release(); err != nil {
					t.Fatal(err)
				}
				if err := start(); err != nil {
					t.Fatalf("retry with the same ports: %v", err)
				}
				waitVersion(t, ctrlPort, "test")
				conn, err := net.DialTimeout("tcp4", address, time.Second)
				if err != nil {
					t.Fatal(err)
				}
				_ = conn.Close()
			})
		}
	}
}
