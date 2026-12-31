//go:build cx_fake

package webhost

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"testing/fstest"

	"clashx/core/internal/cxcore"
)

const (
	directYAML = "mixed-port: 0\ntun: {enable: false}\nmode: direct\nrules: [\"MATCH,DIRECT\"]\n"
	activeYAML = "mixed-port: 0\ntun: {enable: false}\nmode: rule\n# private-runtime\nrules: [\"MATCH,DIRECT\"]\n"
)

func TestProfileAccess(t *testing.T) {
	store, _, _, err := webStartup(t.TempDir(), "")
	if err != nil {
		t.Fatal(err)
	}
	h := newHandler(options{Files: fstest.MapFS{}, LoginSecret: "login", Profiles: store})
	for _, tc := range []struct {
		method, origin, site string
		cookie               bool
		want                 int
	}{
		{"GET", "", "", false, 401},
		{"PUT", "", "", false, 401},
		{"GET", "https://other.example", "", true, 403},
		{"GET", "", "same-site", true, 403},
		{"GET", "", "cross-site", true, 403},
		{"PUT", "https://other.example", "", true, 403},
		{"PUT", "", "", true, 403},
		{"GET", "", "same-origin", true, 200},
		{"GET", "https://host.example", "", true, 200},
		{"PUT", "https://host.example", "", true, 400},
		{"POST", "https://host.example", "", true, 405},
	} {
		r := httptest.NewRequest(tc.method, "https://host.example"+profilesPath, nil)
		if tc.cookie {
			r.AddCookie(&http.Cookie{Name: sessionCookieName, Value: sessionValue("login")})
		}
		r.Header.Set("Origin", tc.origin)
		r.Header.Set("Sec-Fetch-Site", tc.site)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != tc.want || w.Header().Get("Cache-Control") != "no-store" || !json.Valid(w.Body.Bytes()) || w.Header().Get("Access-Control-Allow-Origin") != "" {
			t.Errorf("%+v: status %d, headers %v", tc, w.Code, w.Header())
		}
	}
}

// Only DIRECT is used here. Real proxy adapters have an upstream asynchronous
// finalizer racing the next reload's log.SetLevel under -race.
func startProfiles(t *testing.T, home, explicit string) http.Handler {
	t.Helper()
	store, source, fallback, err := webStartup(home, explicit)
	if err != nil {
		t.Fatal(err)
	}
	restore := cxcore.SetEngineFactory(cxcore.FakeEngineFactory())
	defer restore()
	cxcore.SetHome(home)
	cxcore.SetConfigPath(source)
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := ln.Addr().String()
	_ = ln.Close()
	if err := store.Start(fallback, addr, "core"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(cxcore.StopAll)
	return newHandler(options{Files: fstest.MapFS{}, LoginSecret: "login", CoreSecret: "core", CoreAddr: addr, Profiles: store})
}

type profileJSON = map[string]any

func profileRequest(h http.Handler, method, path string, body []byte) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, bytes.NewReader(body))
	r.Header.Set("Authorization", "Bearer login")
	r.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w
}

func profileAPI(t *testing.T, h http.Handler, method, path string, req profileJSON, status int) profileJSON {
	t.Helper()
	body, err := json.Marshal(req)
	if err != nil {
		t.Fatal(err)
	}
	w := profileRequest(h, method, path, body)
	if w.Code != status {
		t.Fatalf("%s %s: got %d, want %d: %s", method, path, w.Code, status, w.Body.String())
	}
	if strings.HasPrefix(path, profilesPath) && (w.Header().Get("Cache-Control") != "no-store" || strings.Contains(w.Body.String(), "private-runtime")) {
		t.Fatal("cacheable profile response or leaked runtime")
	}
	if status == 204 {
		if w.Body.Len() != 0 {
			t.Fatal("204 returned a body")
		}
		return nil
	}
	var data profileJSON
	if err := json.Unmarshal(w.Body.Bytes(), &data); err != nil {
		t.Fatal(err)
	}
	if status >= 400 && (len(data) != 1 || data["message"] == nil || strings.Contains(w.Body.String(), "private-token")) {
		t.Fatal("invalid or sensitive error response")
	}
	return data
}

func newProfile(id string) profileJSON {
	return profileJSON{"id": id, "name": "test", "url": "https://example.org/sub?secret=private-token", "rawYaml": "# original\nrules: [\"MATCH,DIRECT\"]\n", "updatedAt": "2026-02-01T08:00:00.012345+08:00"}
}

func TestProfileLibraryLifecycle(t *testing.T) {
	home := t.TempDir()
	initial := filepath.Join(home, "config.yaml")
	unused := filepath.Join(home, "active.yaml")
	file := filepath.Join(home, cxcore.ProfilesFile)
	if err := os.WriteFile(initial, []byte(directYAML), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(unused, []byte(activeYAML), 0o600); err != nil {
		t.Fatal(err)
	}
	h := startProfiles(t, home, "")
	get := func() profileJSON { t.Helper(); return profileAPI(t, h, "GET", profilesPath, nil, 200) }
	mode := func(want string) {
		t.Helper()
		if got := profileAPI(t, h, "GET", "/api/configs", nil, 200)["mode"]; got != want {
			t.Fatalf("running mode = %v, want %s", got, want)
		}
	}
	mode("direct")
	rev := "0"
	put := func(active string, changes profileJSON) {
		t.Helper()
		changes["revision"] = rev
		changes["activeProfileId"] = active
		response := profileAPI(t, h, "PUT", profilesPath, changes, 200)
		next, ok := response["revision"].(string)
		if len(response) != 1 || !ok || next == "" || next == rev || next == "0" {
			t.Fatal("invalid PUT response")
		}
		rev = next
	}
	profileAPI(t, h, "PUT", "/api/configs?force=true", profileJSON{"payload": directYAML}, 409)
	if got := get(); len(got) != 3 || got["revision"] != rev || got["activeProfileId"] != "" || len(got["profiles"].([]any)) != 0 {
		t.Fatal("expected an empty library")
	}
	profileAPI(t, h, "GET", profilesPath+"?revision=0", nil, 204)
	a, b := newProfile("p_a"), newProfile("p_b")
	b["url"] = ""
	put("p_a", profileJSON{"profile": a, "payload": activeYAML})
	mode("rule")
	if info, err := os.Stat(file); err != nil || info.Mode().Perm() != 0o600 {
		t.Fatalf("unsafe store: %v %v", info, err)
	}
	for path, want := range map[string]string{initial: directYAML, unused: activeYAML} {
		if data, err := os.ReadFile(path); err != nil || string(data) != want {
			t.Fatalf("startup files changed: %s", path)
		}
	}
	if w := profileRequest(h, "GET", "/profiles.json", nil); w.Code != 404 {
		t.Fatal("served the library as a static file")
	}
	profileAPI(t, h, "PUT", "/api/configs?force=true", profileJSON{"payload": directYAML}, 409)
	profileAPI(t, h, "PUT", "/api/configs/", profileJSON{"path": initial}, 409)
	mode("rule")
	patch := func(tag string, status int) string {
		t.Helper()
		r := httptest.NewRequest("PATCH", "/api/configs", strings.NewReader(`{"mode":"global"}`))
		r.Header.Set("Authorization", "Bearer login")
		if tag != "" {
			r.Header.Set("If-Match", `"`+tag+`"`)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != status {
			t.Fatalf("patch: %d %s", w.Code, w.Body.String())
		}
		return w.Header().Get("ETag")
	}
	patch("", 409)
	tag := patch(rev, 204)
	patch(rev, 409)
	old := rev
	rev = get()["revision"].(string)
	if rev == old || tag != `"`+rev+`"` {
		t.Fatal("patch not reflected in revision")
	}
	profileAPI(t, h, "PUT", profilesPath, profileJSON{"revision": old, "activeProfileId": "p_a", "payload": directYAML}, 409)
	cxcore.StopAll()
	h = startProfiles(t, home, "")
	mode("global")
	put("p_a", profileJSON{"profile": b})
	a["name"] = "renamed"
	a["updatedAt"] = "2026-02-02T00:00:00Z"
	put("p_a", profileJSON{"profile": a})
	mode("global") // neither metadata nor an inactive record reapplies the runtime
	got := get()
	items := got["profiles"].([]any)
	if len(got) != 3 || got["revision"] != rev || got["activeProfileId"] != "p_a" || len(items) != 2 || items[0].(profileJSON)["id"] != "p_b" || items[0].(profileJSON)["updatedAt"] != "2026-02-01T00:00:00.012345Z" || items[1].(profileJSON)["rawYaml"] != a["rawYaml"] {
		t.Fatal("incorrect profile order, time, or raw source")
	}
	profileAPI(t, h, "GET", profilesPath+"?revision="+rev, nil, 204)
	put("p_a", profileJSON{"payload": activeYAML})
	mode("rule")
	cxcore.StopAll()
	h = startProfiles(t, home, initial)
	mode("direct")
	if got := get(); got["activeProfileId"] != "" || got["revision"] == rev || len(got["profiles"].([]any)) != 2 {
		t.Fatal("explicit startup claimed a selection or lost entries")
	}
	rev = get()["revision"].(string)
	b["name"] = "temporary edit"
	put("", profileJSON{"profile": b})
	patch(rev, 204)
	mode("global")
	cxcore.StopAll()
	h = startProfiles(t, home, "")
	mode("rule")
	// A tab that went offline after the rename still knows the override's
	// revision. It must refresh before it can mutate the restored runtime.
	got = profileAPI(t, h, "GET", profilesPath+"?revision="+rev, nil, 200)
	if got["activeProfileId"] != "p_a" || got["revision"] == rev || got["profiles"].([]any)[0].(profileJSON)["name"] != b["name"] {
		t.Fatal("did not restore committed selection and persist the rename under a fresh revision")
	}
	patch(rev, 409)
	profileAPI(t, h, "PUT", profilesPath, profileJSON{"revision": rev, "activeProfileId": "", "payload": directYAML}, 409)
	mode("rule")
	rev = got["revision"].(string)
	put("p_b", profileJSON{"payload": directYAML})
	mode("direct")
	put("p_a", profileJSON{"deleteId": "p_b", "payload": activeYAML})
	mode("rule")
	put("", profileJSON{"deleteId": "p_a", "payload": directYAML})
	mode("direct")
	cxcore.StopAll()
	if err := os.WriteFile(initial, []byte(activeYAML), 0o600); err != nil {
		t.Fatal(err)
	}
	h = startProfiles(t, home, "")
	mode("direct")
	if got := get(); got["activeProfileId"] != "" || got["revision"] != rev || len(got["profiles"].([]any)) != 0 {
		t.Fatal("last deletion not persisted")
	}
}

func TestProfileDiffAccess(t *testing.T) {
	store, _, _, err := webStartup(t.TempDir(), "")
	if err != nil {
		t.Fatal(err)
	}
	h := newHandler(options{Files: fstest.MapFS{}, LoginSecret: "login", Profiles: store})
	for _, tc := range []struct {
		method, path, origin, site string
		cookie                     bool
		want                       int
	}{
		{"POST", profilesDiffPath, "", "", false, 401},
		{"POST", profilesDiffPath, "https://other.example", "", true, 403},
		{"POST", profilesDiffPath, "", "", true, 403},
		{"GET", profilesDiffPath, "https://host.example", "", true, 405},
		{"POST", profilesDiffPath, "https://host.example", "", true, 400},
		{"PUT", profilesDiffPath, "https://host.example", "", true, 405},
	} {
		r := httptest.NewRequest(tc.method, "https://host.example"+tc.path, strings.NewReader(`{}`))
		if tc.cookie {
			r.AddCookie(&http.Cookie{Name: sessionCookieName, Value: sessionValue("login")})
		}
		r.Header.Set("Origin", tc.origin)
		r.Header.Set("Sec-Fetch-Site", tc.site)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != tc.want || w.Header().Get("Cache-Control") != "no-store" || !json.Valid(w.Body.Bytes()) || w.Header().Get("Access-Control-Allow-Origin") != "" {
			t.Errorf("%+v: status %d, headers %v body %s", tc, w.Code, w.Header(), w.Body.String())
		}
	}
}

func TestProfileRuntimeDiff(t *testing.T) {
	h := startProfiles(t, t.TempDir(), "")
	a := newProfile("p_a")
	a["rawYaml"] = "rules: [\"MATCH,DIRECT\"]\n"
	first := profileAPI(t, h, "PUT", profilesPath, profileJSON{
		"revision": "0", "activeProfileId": "p_a", "profile": a, "payload": activeYAML,
	}, 200)
	rev := first["revision"].(string)
	diff := func(revision, active, payload string, status int) profileJSON {
		t.Helper()
		request := profileJSON{"revision": revision, "activeProfileId": active}
		if payload != "" {
			request["payload"] = payload
		}
		return profileAPI(t, h, "POST", profilesPath+"/diff", request, status)
	}
	if got := diff(rev, "p_a", activeYAML, 200); got["same"] != true {
		t.Fatalf("identical runtime not matched: %v", got)
	}
	equivalent := "rules: ['MATCH,DIRECT']\nmode: rule\ntun:\n  enable: false\nmixed-port: 0\n"
	if got := diff(rev, "p_a", equivalent, 200); got["same"] != true {
		t.Fatalf("formatting-only runtime difference not matched: %v", got)
	}
	if got := diff(rev, "p_a", directYAML, 200); got["same"] != false {
		t.Fatalf("different runtime matched: %v", got)
	}
	if got := diff(rev, "p_b", activeYAML, 200); got["same"] != false {
		t.Fatalf("different active profile matched: %v", got)
	}
	multiDocument := activeYAML + "---\nrules: []\n"
	if got := diff(rev, "p_a", multiDocument, 200); got["same"] != false {
		t.Fatalf("multi-document payload matched live runtime: %v", got)
	}
	if got := diff(rev, "p_a", "", 400); got["message"] == nil {
		t.Fatalf("missing payload accepted: %v", got)
	}
	profileAPI(t, h, "PUT", profilesPath, profileJSON{
		"revision": rev, "activeProfileId": "p_a", "payload": multiDocument,
	}, 400)
	old := rev
	r := httptest.NewRequest("PATCH", "/api/configs", strings.NewReader(`{"mode":"global"}`))
	r.Header.Set("Authorization", "Bearer login")
	r.Header.Set("If-Match", `"`+rev+`"`)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	if w.Code != 204 {
		t.Fatalf("mode patch failed: %d %s", w.Code, w.Body.String())
	}
	rev = profileAPI(t, h, "GET", profilesPath, nil, 200)["revision"].(string)
	patched := strings.Replace(activeYAML, "mode: rule", "mode: global", 1)
	if got := diff(rev, "p_a", patched, 200); got["same"] != true {
		t.Fatalf("live-patched runtime not matched: %v", got)
	}
	diff(old, "p_a", patched, 409)
}

func TestWebPatchKeepsAliasValuesAcrossRestart(t *testing.T) {
	for _, tc := range []struct {
		name, source string
	}{
		{"mode", "mode: &original rule\nmetadata: *original\ntun: {enable: false}"},
		{"enabled", "mode: rule\ntun: {enable: &original false}\nallow-lan: *original"},
		{"tun", "mode: rule\ntun: &original {enable: false, mtu: 1400}\nmetadata: *original"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			home := t.TempDir()
			if err := os.WriteFile(filepath.Join(home, "config.yaml"), []byte(tc.source), 0600); err != nil {
				t.Fatal(err)
			}
			h := startProfiles(t, home, "")
			r := httptest.NewRequest("PATCH", "/api/configs", strings.NewReader(`{"mode":"global","tun":{"enable":false}}`))
			r.Header.Set("Authorization", "Bearer login")
			r.Header.Set("If-Match", `"0"`)
			w := httptest.NewRecorder()
			h.ServeHTTP(w, r)
			cxcore.StopAll()
			if w.Code != 204 {
				t.Fatalf("patch: %d %s", w.Code, w.Body.String())
			}
			data, err := os.ReadFile(filepath.Join(home, cxcore.ProfilesFile))
			var saved struct{ Runtime string }
			if err != nil || json.Unmarshal(data, &saved) != nil {
				t.Fatal("missing committed runtime")
			}
			before := decodeTopLevel(t, []byte(tc.source))
			doc := decodeTopLevel(t, []byte(saved.Runtime))
			if !reflect.DeepEqual(doc["metadata"], before["metadata"]) || doc["allow-lan"] != before["allow-lan"] {
				t.Fatalf("changed aliased value: %v", doc)
			}
			h = startProfiles(t, home, "")
			if got := profileAPI(t, h, "GET", "/api/configs", nil, 200); got["mode"] != "global" || got["allow-lan"] != false {
				t.Fatalf("unexpected state after restart: %v", got)
			}
		})
	}
}

func TestMalformedProfileLibraryAndLimits(t *testing.T) {
	home := t.TempDir()
	file := filepath.Join(home, cxcore.ProfilesFile)
	for _, raw := range []string{
		`{`, `null`, `{"revision":"abc","activeProfileId":"missing","profiles":[],"runtime":"rules: []"}`,
		`{"revision":"abc","activeProfileId":"","profiles":null,"runtime":""}`,
		`{"revision":"abc","activeProfileId":"","profiles":[],"runtime":""} {}`,
	} {
		if err := os.WriteFile(file, []byte(raw), 0o600); err != nil {
			t.Fatal(err)
		}
		if _, _, _, err := webStartup(home, ""); err == nil {
			t.Fatal("accepted malformed profile library")
		}
		if data, err := os.ReadFile(file); err != nil || string(data) != raw {
			t.Fatal("overwrote a corrupt library")
		}
	}
	if err := os.Truncate(file, 65<<20); err != nil {
		t.Fatal(err)
	}
	if _, _, _, err := webStartup(home, ""); err == nil {
		t.Fatal("accepted oversized library")
	}
	if err := os.Remove(file); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(home, "config.yaml"), []byte(directYAML), 0o600); err != nil {
		t.Fatal(err)
	}
	h := startProfiles(t, home, "")
	for _, source := range []string{"", "{}", "rules: [", "rules: []\n---\nmode: rule", "- sequence", `{"message":"expired", "code":403}`, "rules: []", "RULES: [\"MATCH,DIRECT\"]", "rules: [\"DOMAIN,example.org\"]", "proxy-providers: {bad: {type: http, url: not-a-url}}", "proxy-providers: {bad: {type: inline, payload: [no]}}"} {
		p := newProfile("invalid")
		p["rawYaml"] = source
		profileAPI(t, h, "PUT", profilesPath, profileJSON{"revision": "0", "activeProfileId": "", "profile": p}, 400)
	}
	large := newProfile("large")
	large["rawYaml"] = strings.Repeat("x", (4<<20)+1)
	profileAPI(t, h, "PUT", profilesPath, profileJSON{"revision": "0", "activeProfileId": "", "profile": large}, 413)
	if _, err := os.Stat(file); !os.IsNotExist(err) {
		t.Fatal("created library after invalid edit")
	}
}

func TestStoredSubscriptionsUseTheSamePolicyAsEdits(t *testing.T) {
	home := t.TempDir()
	file := filepath.Join(home, cxcore.ProfilesFile)
	for _, invalid := range []profileJSON{
		{"url": "http://127.0.0.1/private-token"},
		{"url": "https://example.org:/list"},
		{"rawYaml": `{"error":"expired"}`},
		{"rawYaml": `proxy-providers: {p: {type: http, url: 'https://provider.example/list', URL: 'http://localhost/list'}}`},
	} {
		entry := newProfile("unused")
		for k, v := range invalid {
			entry[k] = v
		}
		data, err := json.Marshal(profileJSON{
			"revision": "abc", "activeProfileId": "", "profiles": []profileJSON{entry}, "runtime": directYAML,
		})
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(file, data, 0o600); err != nil {
			t.Fatal(err)
		}
		if _, _, _, err := webStartup(home, ""); err == nil || strings.Contains(err.Error(), "private-token") {
			t.Fatalf("invalid saved subscription accepted or disclosed: %v", err)
		}
		if after, err := os.ReadFile(file); err != nil || !bytes.Equal(after, data) {
			t.Fatal("rejected catalog was modified")
		}
	}
}

func TestProfileRuntimePolicyAndStartupOverride(t *testing.T) {
	home := t.TempDir()
	initial := filepath.Join(home, "config.yaml")
	if err := os.WriteFile(initial, []byte(directYAML), 0o600); err != nil {
		t.Fatal(err)
	}
	h := startProfiles(t, home, "")
	p := newProfile("a")
	p["rawYaml"] = "proxies:\nrules:\nproxy-providers: {ok: {type: http, url: 'https://provider.example/list'}}"
	put := func(rev, id string, p profileJSON, payload string, status int) profileJSON {
		t.Helper()
		req := profileJSON{"revision": rev, "activeProfileId": id, "profile": p}
		if payload != "" {
			req["payload"] = payload
		}
		return profileAPI(t, h, "PUT", profilesPath, req, status)
	}
	rev := put("0", "a", p, activeYAML, 200)["revision"].(string)
	for _, payload := range []string{
		directYAML + "allow-lan: true\n",
		directYAML + "external-controller: '127.0.0.1:1'\n",
	} {
		rev = put(rev, "a", nil, payload, 200)["revision"].(string)
		if c := profileAPI(t, h, "GET", "/api/configs", nil, 200); c["allow-lan"] != false {
			t.Fatalf("ignored listener/controller field changed configs: %v", c)
		}
	}
	for _, source := range []string{
		"rules: [\"MATCH,DIRECT\"]\nproxy-providers: {test: {type: http, url: 'http://127.0.0.1/list'}}",
		"rule-providers: {test: {type: http, url: 'http://[fec0::1]/list'}}",
		"rule-providers: {test: {type: http, url: 'http://printer.local/list'}}",
		"proxy-providers: {test: {type: http, url: 'https://provider.example/list', URL: 'http://localhost/list'}}",
		"rule-providers: {test: {type: file, path: ./rules/list.yaml, Path: profiles.json}}",
		"rule-providers: {test: {type: inline, Type: http, payload: ['example.org']}}",
		"proxy-providers: {test: {Type: http, URL: 'http://localhost/list'}}",
	} {
		bad := newProfile("b")
		bad["rawYaml"] = source
		put(rev, "a", bad, "", 400)
	}
	profileAPI(t, h, "GET", profilesPath+"?revision="+rev, nil, 204)
	// A local file may not attach a subscription URL to its saved runtime.
	p["url"] = ""
	rev = put(rev, "a", p, directYAML+"allow-lan: true\nbind-address: 127.0.0.1\n", 200)["revision"].(string)
	cxcore.StopAll()
	h = startProfiles(t, home, initial)
	rev = profileAPI(t, h, "GET", profilesPath, nil, 200)["revision"].(string)
	p["url"] = "https://example.org/sub"
	put(rev, "", p, "", 400)
	cxcore.StopAll()
	h = startProfiles(t, home, "")
	if c := profileAPI(t, h, "GET", "/api/configs", nil, 200); c["allow-lan"] != false {
		t.Fatal("saved runtime ignored allow-lan=false policy")
	}
}

func TestWebPatchPreservesInheritedTunWithoutEnablingIt(t *testing.T) {
	for _, source := range []string{
		"base: &base {tun: {enable: false, mtu: 1400}}\n<<: *base\n",
		"base: &base {enable: false, mtu: 1400}\ntun: *base\n",
	} {
		home := t.TempDir()
		if err := os.WriteFile(filepath.Join(home, "config.yaml"), []byte(source), 0o600); err != nil {
			t.Fatal(err)
		}
		h := startProfiles(t, home, "")
		r := httptest.NewRequest("PATCH", "/api/configs", strings.NewReader(`{"tun":{"enable":false}}`))
		r.Header.Set("Authorization", "Bearer login")
		r.Header.Set("If-Match", `"0"`)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		cxcore.StopAll()
		if w.Code != 204 {
			t.Fatalf("patch: %d %s", w.Code, w.Body.String())
		}
		data, err := os.ReadFile(filepath.Join(home, cxcore.ProfilesFile))
		var saved struct{ Runtime string }
		if err != nil || json.Unmarshal(data, &saved) != nil {
			t.Fatal("missing committed runtime")
		}
		tun := decodeTopLevel(t, []byte(saved.Runtime))["tun"].(map[string]any)
		if tun["mtu"] != 1400 || tun["enable"] != false {
			t.Errorf("lost inherited TUN: %v", tun)
		}
	}
}

func TestProfileApplyIgnoresListenerMoves(t *testing.T) {
	home := t.TempDir()
	probe, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := probe.Addr().(*net.TCPAddr).Port
	_ = probe.Close()
	other, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.2:%d", port))
	if err != nil {
		t.Skip("loopback alias unavailable")
	}
	defer other.Close()
	initial := strings.Replace(directYAML, "mixed-port: 0", fmt.Sprintf("mixed-port: %d", port), 1)
	if err := os.WriteFile(filepath.Join(home, "config.yaml"), []byte(initial), 0o600); err != nil {
		t.Fatal(err)
	}
	h := startProfiles(t, home, "")
	target := strings.Replace(initial, "mode: direct", "mode: rule\nallow-lan: true\nbind-address: 127.0.0.2", 1)
	local := newProfile("a")
	local["url"] = ""
	profileAPI(t, h, "PUT", profilesPath, profileJSON{"revision": "0", "activeProfileId": "a", "profile": local, "payload": target}, 200)
	got := profileAPI(t, h, "GET", "/api/configs", nil, 200)
	if got["mode"] != "rule" || got["mixed-port"] != float64(port) || got["allow-lan"] != false {
		t.Fatalf("ignored listener fields changed runtime: %v", got)
	}
}

func TestProfileMutationErrorsAndConcurrentSessions(t *testing.T) {
	home := t.TempDir()
	file := filepath.Join(home, cxcore.ProfilesFile)
	if err := os.WriteFile(filepath.Join(home, "config.yaml"), []byte(directYAML), 0o600); err != nil {
		t.Fatal(err)
	}
	h := startProfiles(t, home, "")
	results := make(chan *httptest.ResponseRecorder, 2)
	for _, id := range []string{"one", "two"} {
		body, _ := json.Marshal(profileJSON{"revision": "0", "activeProfileId": id, "profile": newProfile(id), "payload": activeYAML})
		go func() { results <- profileRequest(h, "PUT", profilesPath, body) }()
	}
	statuses := map[int]int{}
	for range 2 {
		statuses[(<-results).Code]++
	}
	if statuses[200] != 1 || statuses[409] != 1 {
		t.Fatalf("concurrent writes: %v", statuses)
	}
	got := profileAPI(t, h, "GET", profilesPath, nil, 200)
	id := got["activeProfileId"].(string)
	rev := got["revision"].(string)
	before, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	if len(got["profiles"].([]any)) != 1 || !bytes.Contains(before, []byte("private-runtime")) {
		t.Fatal("unexpected persisted state")
	}
	profileAPI(t, h, "PUT", profilesPath, profileJSON{"revision": "0", "activeProfileId": "", "payload": directYAML}, 409)
	changed := newProfile(id)
	changed["rawYaml"] = "rules: [\"MATCH,REJECT\"]"
	badURL := newProfile("other")
	badURL["url"] = "file:///private-token"
	for _, req := range []profileJSON{
		{"profile": changed}, {"profile": badURL}, {"profile": newProfile("../other")},
		{"activeProfileId": "", "deleteId": id}, {"activeProfileId": "missing", "payload": directYAML},
		{"deleteId": "missing"}, {"profile": changed, "deleteId": id, "payload": activeYAML},
		{"payload": "rules: [private-token"}, {"payload": "rules: [\"MATCH,private-token\"]"},
		{"path": "private-token"},
	} {
		req["revision"] = rev
		if _, ok := req["activeProfileId"]; !ok {
			req["activeProfileId"] = id
		}
		profileAPI(t, h, "PUT", profilesPath, req, 400)
	}
	if after, err := os.ReadFile(file); err != nil || !bytes.Equal(before, after) {
		t.Fatal("rejected mutation changed file")
	}
	if err := os.Rename(file, file+".bak"); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(file+".bak", file); err != nil {
		t.Fatal(err)
	}
	profileAPI(t, h, "PUT", profilesPath, profileJSON{"revision": rev, "activeProfileId": "", "payload": directYAML}, 500)
	if _, _, _, err := webStartup(home, ""); err == nil {
		t.Fatal("followed store symlink")
	}
	if info, err := os.Lstat(file); err != nil || info.Mode()&os.ModeSymlink == 0 {
		t.Fatal("replaced store symlink")
	}
	profileAPI(t, h, "GET", profilesPath+"?revision="+rev, nil, 204)
	if got := profileAPI(t, h, "GET", "/api/configs", nil, 200)["mode"]; got != "rule" {
		t.Fatal("failed mutation changed running configuration")
	}
	if files, _ := filepath.Glob(filepath.Join(home, ".cx-*.tmp")); len(files) > 0 {
		t.Fatal("leaked temporary file")
	}
}

// Two tabs can have different catalogs with an identically named group and
// members. Rechecking only the group and node names would change the new one.
func TestProxySelectionRequiresCurrentCatalog(t *testing.T) {
	home := t.TempDir()
	const group = "profile: {store-selected: false}\nproxy-groups: [{name: Shared, type: select, proxies: [DIRECT, REJECT]}]\n"
	if err := os.WriteFile(filepath.Join(home, "config.yaml"), []byte(activeYAML+group), 0600); err != nil {
		t.Fatal(err)
	}
	h := startProfiles(t, home, "")
	old := profileAPI(t, h, "GET", profilesPath, nil, 200)["revision"].(string)
	p := newProfile("new")
	p["url"] = ""
	p["rawYaml"] = directYAML + group
	current := profileAPI(t, h, "PUT", profilesPath, profileJSON{
		"revision": old, "activeProfileId": "new", "profile": p, "payload": directYAML + group,
	}, 200)["revision"].(string)
	for _, tc := range []struct {
		revision string
		code     int
		choice   string
	}{{old, 409, "DIRECT"}, {"", 409, "DIRECT"}, {current, 204, "REJECT"}} {
		r := httptest.NewRequest(http.MethodPut, "/api/proxies/Shared", strings.NewReader(`{"name":"REJECT"}`))
		r.Header.Set("Authorization", "Bearer login")
		if tc.revision != "" {
			r.Header.Set("If-Match", `"`+tc.revision+`"`)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != tc.code {
			t.Errorf("selection for %q: got %d, want %d", tc.revision, w.Code, tc.code)
		}
		proxies := profileAPI(t, h, "GET", "/api/proxies", nil, 200)["proxies"].(profileJSON)
		if got := proxies["Shared"].(profileJSON)["now"]; got != tc.choice {
			t.Errorf("choice for %q: got %v, want %s", tc.revision, got, tc.choice)
		}
	}
}
