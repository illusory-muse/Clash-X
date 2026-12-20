package cxcore

import (
	"strings"
	"testing"

	"github.com/metacubex/mihomo/component/auth"
)

func TestExitProxyDialAddressSelectsReachableProtocol(t *testing.T) {
	cases := []struct {
		name    string
		snap    exitProxySnapshot
		address string
		http    bool
	}{
		{"mixed loopback", exitProxySnapshot{mixedPort: 7890, httpPort: 80}, "127.0.0.1:7890", false},
		{"socks fallback", exitProxySnapshot{socksPort: 1080, httpPort: 80}, "127.0.0.1:1080", false},
		{"http-only port", exitProxySnapshot{httpPort: 8080}, "127.0.0.1:8080", true},
		{"wildcard lan", exitProxySnapshot{mixedPort: 7890, allowLan: true, bindAddress: "*"}, "127.0.0.1:7890", false},
		{"explicit lan", exitProxySnapshot{mixedPort: 7890, allowLan: true, bindAddress: "192.168.1.5"}, "192.168.1.5:7890", false},
		{"ipv6 wildcard", exitProxySnapshot{mixedPort: 7890, allowLan: true, bindAddress: "::"}, "[::1]:7890", false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			network, address, httpMode, info, err := exitProxyDialAddress(&tc.snap)
			if err != nil {
				t.Fatal(err)
			}
			if network != "tcp" || address != tc.address || httpMode != tc.http || info != nil {
				t.Fatalf("got %q %q http=%v auth=%v", network, address, httpMode, info)
			}
		})
	}
}

func TestExitProxyDialAddressCarriesAuthentication(t *testing.T) {
	snap := &exitProxySnapshot{
		mixedPort: 7890,
		users:     []auth.AuthUser{{User: "local", Pass: "secret"}},
	}
	_, _, httpMode, info, err := exitProxyDialAddress(snap)
	if err != nil || httpMode || info == nil || info.User != "local" || info.Password != "secret" {
		t.Fatalf("unexpected auth state: http=%v info=%v err=%v", httpMode, info, err)
	}
	_, _, _, _, err = exitProxyDialAddress(&exitProxySnapshot{})
	if err == nil || !strings.Contains(err.Error(), "本地代理端口") {
		t.Fatalf("missing port should be descriptive, got %v", err)
	}
}
