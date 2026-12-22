//go:build cx_runtime

package cxcore

import (
	"encoding/json"
	"fmt"
	"net"
	"testing"
)

func TestAcceptDuringProfileReload(t *testing.T) {
	port, ctrl, secret := startControlTestCore(t, "")
	addr := fmt.Sprintf("127.0.0.1:%d", port)
	stop := make(chan struct{})
	done := make(chan error, 1)
	go func() {
		for {
			select {
			case <-stop:
				done <- nil
				return
			default:
			}
			if err := socksGreeting(addr); err != nil {
				done <- err
				return
			}
		}
	}()
	defer func() {
		close(stop)
		if err := <-done; err != nil {
			t.Error(err)
		}
	}()
	for i := range 6 {
		raw := fmt.Sprintf("mixed-port: %d\nlan-allowed-ips: ['127.0.0.0/8']\nlan-disallowed-ips: ['192.0.2.%d/32']\nrules: ['MATCH,DIRECT']", port, i)
		body, _ := json.Marshal(map[string]string{"payload": raw})
		if resp, reply := controlRequest(t, "PUT", "http://"+ctrl+"/configs", secret, body); resp.StatusCode != 204 {
			t.Fatalf("reload %d: %d %s", i, resp.StatusCode, reply)
		}
	}
}

func TestCustomListenerFailedBindRestoresPrevious(t *testing.T) {
	occupied, err := net.ListenPacket("udp4", fmt.Sprintf("127.0.0.1:%d", freePort(t)))
	if err != nil {
		t.Fatal(err)
	}
	defer occupied.Close()
	busy := occupied.LocalAddr().(*net.UDPAddr).Port
	original := freePort(t)
	custom := func(port int) string {
		return fmt.Sprintf("listeners: [{name: local, type: mixed, listen: 127.0.0.1, port: %d, udp: true}]", port)
	}
	mixed, ctrl, secret := startControlTestCore(t, custom(original))
	raw := fmt.Sprintf("mixed-port: %d\n%s\nrules: ['MATCH,DIRECT']", mixed, custom(busy))
	body, _ := json.Marshal(map[string]string{"payload": raw})
	if resp, reply := controlRequest(t, "PUT", "http://"+ctrl+"/configs", secret, body); resp.StatusCode != 409 {
		t.Fatalf("occupied UDP accepted: %d %s", resp.StatusCode, reply)
	}
	dialMixed(t, original)
	dialMixed(t, mixed)
	probe, err := net.Listen("tcp4", occupied.LocalAddr().String())
	if err != nil {
		t.Fatalf("partially opened TCP listener leaked: %v", err)
	}
	_ = probe.Close()
}
