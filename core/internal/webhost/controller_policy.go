package webhost

import (
	"net/http"
	"net/url"
	"strings"
)

// Only console operations can use the host's controller credential. A new
// Mihomo endpoint must never become public simply by upgrading the engine.
// Profiles and subscriptions terminate at the host, outside this proxy.
func controllerAllowed(method, escapedPath string) bool {
	route, ok := strings.CutPrefix(escapedPath, "/api/")
	if !ok {
		return false
	}
	switch method {
	case http.MethodGet:
		switch route {
		case "version", "configs", "proxies", "providers/proxies", "connections",
			"traffic", "cx/info", "cx/v1/snapshot", "cx/exit-ip", "cx/network", "cx/traffic", "cx/logs":
			return true
		}
		if id, ok := strings.CutPrefix(route, "cx/v1/probes/"); ok {
			return validName(id)
		}
		parts := strings.SplitN(route, "/", 6)
		return len(parts) == 3 && parts[0] == "proxies" && validName(parts[1]) && parts[2] == "delay" ||
			len(parts) == 5 && parts[0] == "providers" && parts[1] == "proxies" &&
				validName(parts[2]) && validName(parts[3]) && parts[4] == "healthcheck"
	case http.MethodPatch:
		// The core checks If-Match against the shared catalog under its write lock.
		return route == "configs"
	case http.MethodPost:
		return route == "cx/v1/providers/refresh" || route == "cx/v1/probes"
	case http.MethodPut:
		group, ok := strings.CutPrefix(route, "proxies/")
		return ok && validName(group)
	case http.MethodDelete:
		if id, ok := strings.CutPrefix(route, "cx/v1/probes/"); ok {
			return validName(id)
		}
		id, ok := strings.CutPrefix(route, "connections/")
		return route == "connections" || ok && validName(id)
	default:
		return false
	}
}

// A slash in a name is escaped by the client. Reject dot segments that
// would change the route when the controller normalizes the decoded path.
func validName(segment string) bool {
	if segment == "" || strings.Contains(segment, "/") {
		return false
	}
	name, err := url.PathUnescape(segment)
	if err != nil {
		return false
	}
	for part := range strings.SplitSeq(name, "/") {
		if part == "." || part == ".." {
			return false
		}
	}
	return true
}
