package cxcore

import (
	"encoding/json"
	"fmt"
	"net"
	"testing"
)

func TestDNSRepeatedHandoffWithActiveProxy(t *testing.T) {
	b := freePort(t)
	a, ctrl, secret := startControlTestCore(t, dnsConfig(b, "192.0.2.1"), b)
	putListeners(t, ctrl, secret, a, customMixed(a), 409)
	dialMixed(t, a)
	checkDNS(t, b, "192.0.2.1")
	putListeners(t, ctrl, secret, a, customMixed(b), 204)
	dialMixed(t, a)
	dialMixed(t, b)
	for i := range 5 {
		ip := fmt.Sprintf("192.0.2.%d", i+2)
		putListeners(t, ctrl, secret, a, dnsConfig(b, ip), 204)
		dialMixed(t, a)
		checkDNS(t, b, ip)
		a, b = b, a
	}
}

func TestDNSHandoffToAndFromPortForward(t *testing.T) {
	port := freePort(t)
	mixed, ctrl, secret := startControlTestCore(t, dnsConfig(port, "192.0.2.1"), port)
	forward := func(p int) string {
		return fmt.Sprintf("tunnels: ['tcp/udp,127.0.0.1:%d,127.0.0.1:1,DIRECT']", p)
	}
	putListeners(t, ctrl, secret, mixed, forward(port), 204)
	assertMixedBound(t, port)
	putListeners(t, ctrl, secret, mixed, dnsConfig(port, "192.0.2.2"), 204)
	checkDNS(t, port, "192.0.2.2")
	putListeners(t, ctrl, secret, mixed, forward(mixed), 409)
	dialMixed(t, mixed)
	checkDNS(t, port, "192.0.2.2")
}

func TestPartialMultiPortBindReturnsPortToDNS(t *testing.T) {
	port := freePort(t)
	mixed, ctrl, secret := startControlTestCore(t, dnsConfig(port, "192.0.2.1"), port)
	for _, config := range []string{"type: sudoku, key: fixture-only", "type: hysteria2-realm, token: fixture-only"} {
		candidate := fmt.Sprintf("listeners: [{name: multi, %s, listen: 127.0.0.1, port: '%d/%d'}]", config, port, mixed)
		putListeners(t, ctrl, secret, mixed, candidate, 409)
		dialMixed(t, mixed)
		checkDNS(t, port, "192.0.2.1")
	}
}

func TestInvalidForwardKeepsDNSAndProxy(t *testing.T) {
	port := freePort(t)
	mixed, ctrl, secret := startControlTestCore(t, dnsConfig(port, "192.0.2.1"), port)
	before := currentController.runtime.dns
	for _, invalid := range []string{
		fmt.Sprintf("tunnels: ['tcp,127.0.0.1:%d,example.test:70000,DIRECT']", port),
		fmt.Sprintf("listeners: [{name: fwd, type: tunnel, network: [udp], listen: 127.0.0.1, port: %d, target: 'example.test:bad'}]", port),
		fmt.Sprintf("listeners: [{name: fwd, type: tunnel, network: [unknown], listen: 127.0.0.1, port: %d, target: 'example.test:80'}]", port),
	} {
		putListeners(t, ctrl, secret, mixed, invalid, 400)
		if currentController.runtime.dns != before {
			t.Fatal("an invalid forward displaced the active DNS listener")
		}
		dialMixed(t, mixed)
		checkDNS(t, port, "192.0.2.1")
	}
}

func TestCustomTLSFailureReturnsSocketsToDNS(t *testing.T) {
	port := freePort(t)
	mixed, ctrl, secret := startControlTestCore(t, dnsConfig(port, "192.0.2.1"), port)
	for _, kind := range []string{"mixed", "http", "socks"} {
		// Each of these constructors validates TLS only after taking the TCP socket.
		invalid := fmt.Sprintf("listeners: [{name: tls, type: %s, listen: 127.0.0.1, port: %d, certificate: invalid, private-key: invalid}]", kind, port)
		putListeners(t, ctrl, secret, mixed, invalid, 409)
		dialMixed(t, mixed)
		checkDNS(t, port, "192.0.2.1")
	}
}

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
	mixed, ctrl, secret := startControlTestCore(t, customMixed(original), original)
	putListeners(t, ctrl, secret, mixed, customMixed(busy), 409)
	dialMixed(t, original)
	dialMixed(t, mixed)
	probe, err := net.Listen("tcp4", occupied.LocalAddr().String())
	if err != nil {
		t.Fatalf("partially opened TCP listener leaked: %v", err)
	}
	_ = probe.Close()
}
