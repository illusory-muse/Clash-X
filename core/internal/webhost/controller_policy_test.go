package webhost

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestConsoleControllerOperations(t *testing.T) {
	for method, routes := range map[string][]string{
		"GET": {
			"version", "configs", "proxies", "providers/proxies", "connections",
			"traffic", "cx/info", "cx/v1/snapshot", "cx/exit-ip", "cx/network", "cx/traffic", "cx/logs",
			"proxies/HK%2FUS/delay", "providers/proxies/Office%2FHome/Node%201%2F2/healthcheck",
			"cx/v1/probes/p1",
		},
		"PATCH":  {"configs"},
		"POST":   {"cx/v1/providers/refresh", "cx/v1/probes"},
		"PUT":    {"proxies/A%2FB"},
		"DELETE": {"connections", "connections/123", "cx/v1/probes/p1"},
	} {
		for _, route := range routes {
			if !controllerAllowed(method, "/api/"+route) {
				t.Errorf("blocked console operation %s %s", method, route)
			}
		}
	}
}

// Use an in-memory proxy so a rejected route cannot pass this test just
// because the engine would also have rejected the request.
func TestConsoleRejectsUnlistedControllerOperations(t *testing.T) {
	proxy := http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
		t.Fatalf("unexpected controller call %s %s", r.Method, r.URL.EscapedPath())
	})
	handler := newAPIHandler(options{LoginSecret: "login"}, proxy)
	for _, tc := range []struct {
		method string
		path   string
		status int
	}{
		{"POST", "/api/cx/mode", 403},
		{"POST", "/api/cx/shutdown", 403},
		{"PUT", "/api/configs?force=true", 409},
		{"PUT", "/api/configs/", 409},
		{"PATCH", "/api/configs/geo", 403},
		{"PATCH", "/api/cx/v1/snapshot", 403},
		{"GET", "/api/cx/v1/unknown", 403},
		{"DELETE", "/api/connections/id/extra", 403},
		{"PUT", "/api/providers/proxies/Office", 403},
		{"GET", "/api/cx/v1/providers/refresh", 403},
		{"PUT", "/api/cx/v1/providers/refresh", 403},
		{"POST", "/api/cx/v1/providers/refresh/extra", 403},
		{"POST", "/api/cx/v1/providers/refresh/", 403},
		{"GET", "/api/proxies/name/extra/delay", 403},
		{"PUT", "/api/proxies/%2E%2E%2Fconfigs", 403},
		{"PUT", "/api/proxies/%2e", 403},
		{"PUT", "/api/proxies/", 403},
		{"GET", "/api/proxies//delay", 403},
		{"GET", "/api/providers/proxies/Office//healthcheck", 403},
		{"GET", "/api/storage", 403},
		{"POST", "/api/future-engine-command", 403},
		{"GET", "/api/cx/v1/probes", 403},
		{"POST", "/api/cx/v1/probes/extra", 403},
		{"PUT", "/api/cx/v1/probes/p1", 403},
		{"DELETE", "/api/cx/v1/probes/", 403},
		{"DELETE", "/api/cx/v1/probes/%2e%2e", 403},
	} {
		r := httptest.NewRequest(tc.method, tc.path, nil)
		r.Header.Set("Authorization", "Bearer login")
		response := httptest.NewRecorder()
		handler.ServeHTTP(response, r)
		if response.Code != tc.status {
			t.Errorf("%s %s: got %d, want %d", tc.method, tc.path, response.Code, tc.status)
		}
	}
}

func TestSnapshotConsoleAccess(t *testing.T) {
	calls := 0
	proxy := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls++
		w.WriteHeader(http.StatusOK)
	})
	handler := newAPIHandler(options{LoginSecret: "login"}, proxy)
	for _, tc := range []struct {
		origin string
		login  bool
		status int
	}{
		{"", false, 401},
		{"https://other.example", true, 403},
		{"https://console.example", true, 200},
	} {
		r := httptest.NewRequest("GET", "https://console.example/api/cx/v1/snapshot", nil)
		r.Header.Set("Origin", tc.origin)
		if tc.login {
			r.AddCookie(&http.Cookie{Name: sessionCookieName, Value: sessionValue("login")})
		}
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != tc.status || w.Header().Get("Cache-Control") != "no-store" {
			t.Errorf("origin %q login %t: status %d, headers %v", tc.origin, tc.login, w.Code, w.Header())
		}
	}
	if calls != 1 {
		t.Fatalf("expected exactly one authorized snapshot read, got %d", calls)
	}
}
