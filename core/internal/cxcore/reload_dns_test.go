package cxcore

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/miekg/dns"
)

func dnsConfig(port int, ip string) string {
	return fmt.Sprintf("hosts: {fixture.test: '%s'}\ndns: {enable: true, listen: '127.0.0.1:%d', use-hosts: true, default-nameserver: [127.0.0.1], nameserver: ['127.0.0.1:1']}", ip, port)
}

func checkDNS(t *testing.T, port int, ip string) {
	t.Helper()
	for _, network := range []string{"udp", "tcp"} {
		client := &dns.Client{Net: network, Timeout: time.Second}
		msg := new(dns.Msg).SetQuestion("fixture.test.", dns.TypeA)
		reply, _, err := client.Exchange(msg, fmt.Sprintf("127.0.0.1:%d", port))
		if err != nil || len(reply.Answer) != 1 || reply.Answer[0].(*dns.A).A.String() != ip {
			t.Fatalf("DNS %s on %d: expected %s, got %v (%v)", network, port, ip, reply, err)
		}
	}
}

func putListeners(t *testing.T, ctrl, secret string, mixed int, extra string, want int) {
	t.Helper()
	raw := fmt.Sprintf("mixed-port: %d\n%s\nrules: ['MATCH,DIRECT']", mixed, extra)
	body, _ := json.Marshal(map[string]string{"payload": raw})
	if resp, data := controlRequest(t, http.MethodPut, "http://"+ctrl+"/configs", secret, body); resp.StatusCode != want {
		t.Fatalf("reload %s: %d %s, want %d", raw, resp.StatusCode, data, want)
	}
}

func TestStopAllCleansDNSServerAndLateRequests(t *testing.T) {
	port := freePort(t)
	mixed, ctrl, secret := startControlTestCore(t, dnsConfig(port, "192.0.2.1"), port)
	checkDNS(t, port, "192.0.2.1")
	before := currentController.runtime.dns
	putListeners(t, ctrl, secret, mixed, dnsConfig(port, "192.0.2.2"), 204)
	if currentController.runtime.dns != before {
		t.Fatal("same-address reload replaced the DNS sockets")
	}
	checkDNS(t, port, "192.0.2.2")
	StopAll()
	if err := probePort(fmt.Sprintf("127.0.0.1:%d", port), true); err != nil {
		t.Fatalf("DNS listener still bound after StopAll: %v", err)
	}
	req, _ := http.NewRequest(http.MethodGet, "http://"+ctrl+"/version", nil)
	req.Header.Set("Authorization", "Bearer "+secret)
	client := &http.Client{Timeout: time.Second}
	if resp, err := client.Do(req); err == nil {
		_ = resp.Body.Close()
		t.Fatal("controller accepted a request after StopAll")
	}
}

func customMixed(port int) string {
	return fmt.Sprintf("listeners: [{name: extra, type: mixed, listen: 127.0.0.1, port: %d, udp: true}]", port)
}

func TestDNSPortHandoff(t *testing.T) {
	const ip = "192.0.2.1"
	const updated = "192.0.2.2"
	t.Run("mixed to DNS", func(t *testing.T) {
		a, ctrl, secret := startControlTestCore(t, "")
		b := freePort(t)
		putListeners(t, ctrl, secret, b, dnsConfig(a, ip), 204)
		dialMixed(t, b)
		checkDNS(t, a, ip)
	})
	t.Run("DNS to mixed", func(t *testing.T) {
		b := freePort(t)
		a, ctrl, secret := startControlTestCore(t, dnsConfig(b, ip), b)
		putListeners(t, ctrl, secret, b, "", 204)
		dialMixed(t, b)
		if err := probePort(fmt.Sprintf("127.0.0.1:%d", a), true); err != nil {
			t.Fatalf("old mixed port still bound: %v", err)
		}
	})
	t.Run("swap", func(t *testing.T) {
		b := freePort(t)
		a, ctrl, secret := startControlTestCore(t, dnsConfig(b, ip), b)
		putListeners(t, ctrl, secret, b, dnsConfig(a, updated), 204)
		dialMixed(t, b)
		checkDNS(t, a, updated)
	})
	t.Run("DNS to custom", func(t *testing.T) {
		b := freePort(t)
		a, ctrl, secret := startControlTestCore(t, dnsConfig(b, ip), b)
		putListeners(t, ctrl, secret, a, customMixed(b), 204)
		assertMixedBound(t, a)
		assertMixedBound(t, b)
	})
	t.Run("custom to DNS", func(t *testing.T) {
		b := freePort(t)
		a, ctrl, secret := startControlTestCore(t, customMixed(b), b)
		putListeners(t, ctrl, secret, a, dnsConfig(b, updated), 204)
		assertMixedBound(t, a)
		checkDNS(t, b, updated)
	})
	t.Run("conflict", func(t *testing.T) {
		b := freePort(t)
		a, ctrl, secret := startControlTestCore(t, dnsConfig(b, ip), b)
		before := currentController.runtime.dns
		busy, err := net.ListenPacket("udp4", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		defer busy.Close()
		for _, conflict := range []int{a, 0, 65536, busy.LocalAddr().(*net.UDPAddr).Port} {
			putListeners(t, ctrl, secret, a, dnsConfig(conflict, updated), 409)
		}
		if currentController.runtime.dns != before {
			t.Fatal("preflight failure tore down working DNS")
		}
		putListeners(t, ctrl, secret, a, customMixed(a), 409)
		if currentController.runtime.dns != before {
			t.Fatal("unrelated custom listener failure tore down working DNS")
		}
		assertMixedBound(t, a)
		checkDNS(t, b, ip)
	})
}

func TestDNSPreflightChecksOtherAddressesAndProtocols(t *testing.T) {
	for _, onHTTP := range []bool{false, true} {
		t.Run(fmt.Sprintf("HTTP=%t", onHTTP), func(t *testing.T) {
			b := freePort(t)
			c := freePort(t, b)
			old := dnsConfig(b, "192.0.2.1")
			if onHTTP {
				old += fmt.Sprintf("\nport: %d", c)
			}
			a, ctrl, secret := startControlTestCore(t, old, b, c)
			address := fmt.Sprintf("127.0.0.2:%d", a)
			if onHTTP {
				address = fmt.Sprintf("127.0.0.1:%d", c)
			}
			busy, err := net.ListenPacket("udp4", address)
			if err != nil {
				t.Fatal(err)
			}
			defer busy.Close()
			before := currentController.runtime.dns
			candidate := strings.Replace(dnsConfig(a, "192.0.2.2"), fmt.Sprintf("127.0.0.1:%d", a), address, 1)
			putListeners(t, ctrl, secret, b, candidate, 409)
			if currentController.runtime.dns != before {
				t.Fatal("an unrelated UDP conflict tore down the working DNS sockets")
			}
			dialMixed(t, a)
			checkDNS(t, b, "192.0.2.1")
		})
	}
}

func TestDNSPortSwapRollsBackOnPublishFailure(t *testing.T) {
	for _, withCustom := range []bool{false, true} {
		t.Run(fmt.Sprintf("custom=%t", withCustom), func(t *testing.T) {
			dnsPort := freePort(t)
			other := freePort(t, dnsPort)
			old := "mode: rule\n" + dnsConfig(dnsPort, "192.0.2.1")
			if withCustom {
				old += "\n" + customMixed(other)
			}
			mixed, _, _ := startControlTestCore(t, old, dnsPort, other)
			newMixed := dnsPort
			raw := dnsConfig(mixed, "192.0.2.2")
			if withCustom {
				newMixed = other
				raw += "\n" + customMixed(dnsPort)
			}
			next, err := parseRuntime([]byte(fmt.Sprintf("mode: direct\nmixed-port: %d\n%s", newMixed, raw)))
			if err != nil {
				t.Fatal(err)
			}
			coreMu.Lock()
			err = currentController.runtime.replace(next, func() error { return errors.New("injected publication failure") })
			coreMu.Unlock()
			if !errors.Is(err, errPublish) || currentController.runtime.active.General.Mode.String() != "rule" {
				t.Fatalf("swap did not reach publication and restore original mode: %v", err)
			}
			dialMixed(t, mixed)
			if withCustom {
				assertMixedBound(t, other)
			}
			checkDNS(t, dnsPort, "192.0.2.1")
		})
	}
}
