//go:build cx_fake

package cxcore

import (
	"bytes"
	"encoding/json"
	"net/http"
	"testing"

	"clashx/core/internal/application"
)

func TestDesktopControlReceipt(t *testing.T) {
	port, addr, secret := startControlTestCore(t, "unified-delay: true")
	base := "http://" + addr + "/cx/v1/"
	if resp, _ := controlRequest(t, http.MethodGet, base+"snapshot", "wrong", nil); resp.StatusCode != 401 {
		t.Fatal(resp.Status)
	}
	read := func() runtimeSnapshot {
		t.Helper()
		resp, data := controlRequest(t, http.MethodGet, base+"snapshot", secret, nil)
		var view runtimeSnapshot
		if resp.StatusCode != 200 || resp.Header.Get("Cache-Control") != "no-store" ||
			bytes.Contains(data, []byte(secret)) || json.Unmarshal(data, &view) != nil ||
			view.Protocol != 1 || view.Host != "desktop" || view.SessionID == "" || view.MixedPort != port ||
			!view.UnifiedDelay || view.RecoveryRequired {
			t.Fatalf("%s %s", resp.Status, data)
		}
		return view
	}
	v := read()
	mode := "global"
	cmd := application.Command{SessionID: v.SessionID, Expected: &v.Sequence, ID: "first_command_1234", Mode: &mode}
	write := func(want int) {
		t.Helper()
		body, _ := json.Marshal(cmd)
		resp, data := controlRequest(t, http.MethodPut, base+"runtime", secret, body)
		if resp.StatusCode != want {
			t.Fatalf("got %s: %s", resp.Status, data)
		}
	}
	write(200)
	write(409)
	applied := read()
	if applied.Mode != mode || applied.Sequence != 1 || applied.Last == nil || applied.Last.ID != cmd.ID || applied.Last.Outcome != "applied" {
		t.Fatal(applied)
	}
	for _, tc := range []struct {
		method, path, body string
		want               int
	}{
		{"PUT", "/configs", `{"payload":"bad: ["}`, 400},
		{"PATCH", "/configs", `{"unrecognized":true}`, 400},
		{"PATCH", "/configs", `{"mixed-port":-1}`, 409},
		{"POST", "/configs", `{}`, 405},
		{"POST", "/cx/mode", `{"mode":"invalid"}`, 400},
	} {
		resp, _ := controlRequest(t, tc.method, "http://"+addr+tc.path, secret, []byte(tc.body))
		view := read()
		if resp.StatusCode != tc.want || view.Sequence != applied.Sequence || view.Last == nil || *view.Last != *applied.Last || view.Mode != applied.Mode {
			t.Fatalf("%s %s: %s, rejected request changed receipt: %+v", tc.method, tc.path, resp.Status, view)
		}
	}
	bad := "bad: ["
	cmd = application.Command{SessionID: v.SessionID, Expected: &applied.Sequence, ID: "second_command_123", Payload: &bad}
	write(400)
	rejected := read()
	if rejected.Mode != mode || rejected.Sequence != 2 || rejected.Last == nil || rejected.Last.ID != cmd.ID || rejected.Last.Outcome != "rejected" {
		t.Fatal(rejected)
	}
	resp, _ := controlRequest(t, http.MethodPatch, "http://"+addr+"/configs", secret, []byte(`{"mode":"rule"}`))
	if view := read(); resp.StatusCode != 204 || view.Last != nil || view.Sequence != rejected.Sequence+1 {
		t.Fatal("legacy change left a stale receipt")
	}
	resp, _ = controlRequest(t, http.MethodPost, "http://"+addr+"/cx/mode", secret, []byte(`{"mode":"global"}`))
	if view := read(); resp.StatusCode != 200 || view.Sequence != rejected.Sequence+2 || view.Mode != "global" {
		t.Fatal("legacy mode change failed to supersede command sequence")
	}
	dialMixed(t, port)
}
