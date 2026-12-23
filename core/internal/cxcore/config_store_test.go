package cxcore

import (
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"github.com/metacubex/mihomo/constant"

	"clashx/core/internal/profiles"
)

func TestDesktopReloadDoesNotPersistPayloads(t *testing.T) {
	_, ctrl, secret := startControlTestCore(t, "mode: rule")
	initial := constant.Path.Config()
	const base = "mixed-port: 0\nmode: rule\nrules: [\"MATCH,DIRECT\"]\n"
	if err := os.WriteFile(initial, []byte(base), 0o600); err != nil {
		t.Fatal(err)
	}
	request := func(method, auth, body string, want int) {
		t.Helper()
		resp, reply := controlRequest(t, method, "http://"+ctrl+"/configs?force=true", auth, []byte(body))
		if resp.StatusCode != want {
			t.Fatalf("%s /configs: %d, expected %d: %s", method, resp.StatusCode, want, reply)
		}
	}
	request("PUT", secret, `{"payload":"mode: direct"}`, http.StatusNoContent)
	request("PUT", "unauthorized", `{"payload":"mode: rule"}`, http.StatusUnauthorized)
	request("PUT", secret, `{"payload":"rules: ["}`, http.StatusBadRequest)
	request("PATCH", "wrong", `not json`, http.StatusUnauthorized)
	_, raw := controlRequest(t, "GET", "http://"+ctrl+"/configs", secret, nil)
	var cfg map[string]any
	if json.Unmarshal(raw, &cfg) != nil || cfg["mode"] != "direct" {
		t.Fatal("rejected payload changed the last accepted mode")
	}
	if got, err := os.ReadFile(initial); err != nil || string(got) != base {
		t.Fatal("core replaced the host's startup file")
	}
	if _, err := os.Stat(filepath.Join(constant.Path.HomeDir(), "active.yaml")); !os.IsNotExist(err) {
		t.Fatal("core created a second runtime store")
	}
}

func TestCatalogPublishFailureRestoresLivePatchAndGroups(t *testing.T) {
	_, ctrl, secret := startControlTestCore(t, "mode: rule\nproxy-groups: [{name: saved, type: select, proxies: [DIRECT]}]")
	if res, _ := controlRequest(t, "PATCH", "http://"+ctrl+"/configs", secret, []byte(`{"mode":"global"}`)); res.StatusCode != 204 {
		t.Fatal("could not establish live mode")
	}
	s := WebProfiles{home: constant.Path.HomeDir()}
	s.state.Revision = "0"
	next := profiles.State{Catalog: profiles.Catalog{Revision: "next"}, Runtime: "mode: direct\nrules: ['MATCH,DIRECT']"}
	cfg, err := parseRuntime([]byte(next.Runtime))
	if err != nil {
		t.Fatal(err)
	}
	coreMu.Lock()
	err = s.stage(next, true, func(publish func() error) error {
		// Fail the real catalog rename after staging, not the initial path check.
		if err := os.Mkdir(filepath.Join(s.home, ProfilesFile), 0o700); err != nil {
			return err
		}
		return currentController.runtime.replace(cfg, publish)
	})
	coreMu.Unlock()
	if !errors.Is(err, errPublish) || s.state.Revision != "0" {
		t.Fatalf("failed publication changed the catalog: %v", err)
	}
	_, raw := controlRequest(t, "GET", "http://"+ctrl+"/configs", secret, nil)
	var cfgState struct{ Mode string }
	if json.Unmarshal(raw, &cfgState) != nil || cfgState.Mode != "global" {
		t.Fatal("failed publication lost the last live mode")
	}
	_, raw = controlRequest(t, "GET", "http://"+ctrl+"/proxies", secret, nil)
	var result struct{ Proxies map[string]any }
	if json.Unmarshal(raw, &result) != nil || result.Proxies["saved"] == nil {
		t.Fatal("failed publication lost the previous proxy group")
	}
}
