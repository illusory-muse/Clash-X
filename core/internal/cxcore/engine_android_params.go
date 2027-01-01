package cxcore

import (
	"net"
	"strings"
)

// Android TUN addressing, shared by the VpnService builder (Kotlin) and the
// tun.start parameters below. Concord builds its inet4/inet6 addresses and
// DNS hijack list only from what tun.start carries, so the IPv6 pair must
// be sent exactly when Kotlin added it to the interface; otherwise v6 DNS
// queries to fdfe:dcba:9876::2 escape hijack and are routed as traffic.
const (
	androidTunAddress4 = "198.18.0.1/30"
	androidTunDNS4     = "198.18.0.2"
	androidTunAddress6 = "fdfe:dcba:9876::1/126"
	androidTunDNS6     = "fdfe:dcba:9876::2"
)

// tunStartParams assembles the tun.start RPC parameters for the inherited
// VpnService descriptor. Pure (no cgo) so it is unit-testable off-device.
func tunStartParams(handle uint64, ipv6 bool) map[string]any {
	address := []string{androidTunAddress4}
	dns := []string{androidTunDNS4}
	if ipv6 {
		address = append(address, androidTunAddress6)
		dns = append(dns, androidTunDNS6)
	}
	return map[string]any{
		"source":  map[string]any{"kind": "inherited", "handle": handle},
		"address": address,
		"dns":     dns,
	}
}

// networkUpdateParams assembles the network.update RPC parameters. The
// initial update after start carries the system DNS (and default
// interface/gateway when known) without interfaceChanged, so system://
// nameservers work before the first network change; later changes set it.
// networkInfo is "interface|gateway" from the platform host, either side
// possibly empty.
func networkUpdateParams(systemDNS, networkInfo string, interfaceChanged bool) map[string]any {
	params := map[string]any{"interfaceChanged": interfaceChanged}
	var servers []string
	for _, entry := range strings.Split(systemDNS, ",") {
		entry = strings.TrimSpace(entry)
		if entry == "" {
			continue
		}
		if _, _, err := net.SplitHostPort(entry); err != nil {
			entry = net.JoinHostPort(entry, "53")
		}
		servers = append(servers, entry)
	}
	if len(servers) > 0 {
		params["dnsServers"] = servers
	}
	if iface, gateway, ok := strings.Cut(networkInfo, "|"); ok {
		if iface = strings.TrimSpace(iface); iface != "" {
			params["defaultInterface"] = iface
		}
		if gateway = strings.TrimSpace(gateway); gateway != "" {
			params["gateway"] = gateway
		}
	}
	return params
}
