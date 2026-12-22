package cxcore

import (
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/metacubex/mihomo/constant"
)

func TestConfigStoreOnlyCommitsAcceptedPayloads(t *testing.T) {
	home := t.TempDir()
	initial := filepath.Join(home, "config.yaml")
	active := filepath.Join(home, "active.yaml")
	constant.SetHomeDir(home)
	constant.SetConfig(initial)
	t.Cleanup(StopAll)
	const base = "mixed-port: 0\ntun: {enable: false}\nrules: [\"MATCH,DIRECT\"]\n"
	// Real proxy adapters use an asynchronous Mihomo finalizer that races
	// log.SetLevel in the next test. Exercise them in verify_web.py instead.
	const profile = base + "proxy-groups: [{name: saved, type: select, proxies: [DIRECT]}]\n"
	if err := os.WriteFile(initial, []byte(base), 0o600); err != nil {
		t.Fatal(err)
	}
	const secret = "test-secret"
	port := freePort(t)
	ctrl := fmt.Sprintf("127.0.0.1:%d", port)
	if err := StartWithConfigStore([]byte(base), ctrl, secret, active); err != nil {
		t.Fatal(err)
	}
	waitVersion(t, port, secret)
	request := func(method, auth string, values map[string]string, expected int) {
		t.Helper()
		body, err := json.Marshal(values)
		if err != nil {
			t.Fatal(err)
		}
		resp, reply := controlRequest(t, method, "http://"+ctrl+"/configs?force=true", auth, body)
		if resp.StatusCode != expected {
			t.Fatalf("%s /configs: %d, expected %d: %s", method, resp.StatusCode, expected, reply)
		}
		if expected == 500 && !strings.Contains(string(reply), "无法保存") {
			t.Fatalf("missing persistence error: %s", reply)
		}
	}
	request("PUT", secret, map[string]string{"payload": profile}, http.StatusNoContent)
	info, err := os.Stat(active)
	if err != nil || info.Mode().Perm() != 0o600 {
		t.Fatalf("bad saved file: %v %v", info, err)
	}
	request("PUT", "unauthorized", map[string]string{"payload": base}, http.StatusUnauthorized)
	request("PUT", secret, map[string]string{"payload": "rules: ["}, http.StatusBadRequest)
	request("PATCH", secret, map[string]string{"mode": "global"}, http.StatusNoContent)
	request("PUT", secret, map[string]string{"path": initial}, http.StatusNoContent)
	for file, want := range map[string]string{initial: base, active: profile} {
		got, err := os.ReadFile(file)
		if err != nil || string(got) != want {
			t.Fatalf("unexpected file contents for %s: %v", file, err)
		}
	}
	if err := os.Rename(active, active+".bak"); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(active, 0o700); err != nil {
		t.Fatal(err)
	}
	request("PATCH", secret, map[string]string{"mode": "global"}, 204)
	request("PUT", secret, map[string]string{"payload": profile + "mode: direct\n"}, http.StatusInternalServerError)
	_, raw := controlRequest(t, "GET", "http://"+ctrl+"/configs", secret, nil)
	var cfg map[string]any
	if json.Unmarshal(raw, &cfg) != nil || cfg["mode"] != "global" {
		t.Fatal("failed publication lost last live mode")
	}
	_, raw = controlRequest(t, "GET", "http://"+ctrl+"/proxies", secret, nil)
	if strings.Contains(string(raw), `"saved"`) {
		t.Fatal("failed publication left stale group")
	}
	if resp, _ := controlRequest(t, "PATCH", "http://"+ctrl+"/configs", "wrong", []byte(`not json`)); resp.StatusCode != 401 {
		t.Fatal("parsed invalid body before authentication")
	}
}
