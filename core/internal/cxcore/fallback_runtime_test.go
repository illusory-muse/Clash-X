package cxcore

import (
	"encoding/json"
	"strings"
	"testing"
)

// An inline provider avoids scheduling any external checks. Exercise the
// same selection and delay endpoints used by the authenticated client.
func TestControllerAutomaticGroupPolicy(t *testing.T) {
	_, addr, secret := startControlTestCore(t, `profile: {store-selected: false}
proxy-providers:
  nodes: {type: inline, payload: [{type: direct, name: first}, {type: direct, name: second}]}
proxy-groups:
  - {name: "Backup/1", type: fallback, use: [nodes]}
  - {name: Speed, type: url-test, use: [nodes]}
  - {name: "Manual/", type: select, proxies: ["Backup/1", Speed]}`)
	base := "http://" + addr
	for _, group := range []string{"Backup%2F1", "Speed"} {
		url := base + "/proxies/" + group
		resp, data := controlRequest(t, "PUT", url, secret, []byte(`{"name":"second"}`))
		if resp.StatusCode != 403 || !strings.Contains(string(data), "手动选择") {
			t.Fatalf("manual selection in %s: %s %s", group, resp.Status, data)
		}
		resp, data = controlRequest(t, "GET", url, secret, nil)
		var view struct{ Now, Fixed string }
		if resp.StatusCode != 200 || json.Unmarshal(data, &view) != nil || view.Now != "first" || view.Fixed != "" {
			t.Fatalf("automatic selection changed: %s %s", resp.Status, data)
		}
	}
	// A manual group can still select a nested automatic group.
	resp, data := controlRequest(t, "PUT", base+"/proxies/Manual%2F", secret, []byte(`{"name":"Speed"}`))
	if resp.StatusCode != 204 {
		t.Fatalf("nested selection: %s %s", resp.Status, data)
	}
	for _, path := range []string{
		"/proxies/Manual%2F/delay",
		"/proxies/Backup%2F1/delay",
		"/proxies/Speed/delay",
		"/providers/proxies/default/Manual%2F/healthcheck",
	} {
		url := probeURL(addr, path, "http://127.0.0.1:1", 500)
		if resp, data := controlRequest(t, "GET", url, secret, nil); resp.StatusCode != 403 {
			t.Errorf("direct group probe %s: %s %s", path, resp.Status, data)
		}
	}
}
