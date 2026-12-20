//go:build !race

package cxcore

// Mihomo v1.19.35's dns.ReCreateServer assigns package-level server fields
// from management goroutines without synchronization. This test verifies the
// cleanup behavior functionally; the race suite excludes it because that
// unsynchronized write is inside the upstream package.

import (
	"fmt"
	"net"
	"net/http"
	"testing"
	"time"
)

func TestStopAllCleansDNSServerAndLateRequests(t *testing.T) {
	probe, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	dnsPort := probe.LocalAddr().(*net.UDPAddr).Port
	_ = probe.Close()
	_, ctrl, secret := startControlTestCore(t, fmt.Sprintf("dns:\n  enable: true\n  listen: 127.0.0.1:%d\n  enhanced-mode: fake-ip\n  fake-ip-range: 198.18.0.1/16\n  default-nameserver: [223.5.5.5]\n  nameserver: [223.5.5.5]", dnsPort))
	deadline := time.Now().Add(2 * time.Second)
	for {
		probe, udpErr := net.ListenPacket("udp4", fmt.Sprintf("127.0.0.1:%d", dnsPort))
		if udpErr == nil {
			_ = probe.Close()
		}
		tcp, tcpErr := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", dnsPort), 50*time.Millisecond)
		if tcpErr == nil {
			_ = tcp.Close()
		}
		if udpErr != nil && tcpErr == nil {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("DNS listener was never started: udp=%v tcp=%v", udpErr, tcpErr)
		}
		time.Sleep(20 * time.Millisecond)
	}
	StopAll()
	deadline = time.Now().Add(2 * time.Second)
	for {
		probe, err := net.ListenPacket("udp4", fmt.Sprintf("127.0.0.1:%d", dnsPort))
		if err == nil {
			_ = probe.Close()
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("DNS listener still bound after StopAll: %v", err)
		}
		time.Sleep(20 * time.Millisecond)
	}
	req, _ := http.NewRequest(http.MethodGet, "http://"+ctrl+"/version", nil)
	req.Header.Set("Authorization", "Bearer "+secret)
	client := &http.Client{Timeout: time.Second}
	if resp, err := client.Do(req); err == nil {
		_ = resp.Body.Close()
		t.Fatal("controller accepted a request after StopAll")
	}
}
