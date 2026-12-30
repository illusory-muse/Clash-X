package cxcore

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func probeJobRequest(t *testing.T, addr, secret, group, target string, timeout int) probeJobView {
	t.Helper()
	body, _ := json.Marshal(probeRequest{Group: group, URL: target, Timeout: timeout, Expected: "204"})
	resp, data := controlRequest(t, http.MethodPost, "http://"+addr+"/cx/v1/probes", secret, body)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("start probe %s: %s %s", group, resp.Status, data)
	}
	var view probeJobView
	if err := json.Unmarshal(data, &view); err != nil {
		t.Fatal(err)
	}
	return waitProbeJob(t, addr, secret, view.ID)
}

func waitProbeJob(t *testing.T, addr, secret, id string) probeJobView {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		resp, data := controlRequest(t, http.MethodGet, "http://"+addr+"/cx/v1/probes/"+id, secret, nil)
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("poll probe %s: %s %s", id, resp.Status, data)
		}
		var view probeJobView
		if err := json.Unmarshal(data, &view); err != nil {
			t.Fatal(err)
		}
		if view.State != "running" || time.Now().After(deadline) {
			return view
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func TestProbeJobNestedGroupDisplayPlan(t *testing.T) {
	_, addr, secret := startControlTestCore(t, `
proxy-groups:
  - {name: Auto, type: url-test, url: 'http://www.gstatic.com/generate_204', interval: 300, proxies: [DIRECT]}
  - {name: Nested, type: select, proxies: [Auto, DIRECT]}
  - {name: Manual, type: select, proxies: [DIRECT, REJECT]}`)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()

	view := probeJobRequest(t, addr, secret, "Nested", server.URL, 5000)
	if view.State != "done" {
		t.Fatalf("nested job state %q", view.State)
	}
	if len(view.Leaves) != 1 || view.Leaves[0].Ref.Name != "DIRECT" ||
		view.Leaves[0].Outcome != "ok" || view.Leaves[0].Delay < 1 {
		t.Fatalf("unexpected nested leaves: %+v", view.Leaves)
	}
	if len(view.Groups) != 1 || view.Groups[0].Name != "Auto" ||
		view.Groups[0].Delay == nil || *view.Groups[0].Delay < 1 {
		t.Fatalf("unexpected nested groups: %+v", view.Groups)
	}

	manual := probeJobRequest(t, addr, secret, "Manual", server.URL, 5000)
	if manual.State != "done" || len(manual.Leaves) != 1 || manual.Leaves[0].Ref.Name != "DIRECT" {
		t.Fatalf("unexpected manual job: %+v", manual)
	}
	if len(manual.Groups) != 0 {
		t.Fatalf("manual group should not expose nested results: %+v", manual.Groups)
	}
}

func TestProbeJobLoadBalanceAveragesMembers(t *testing.T) {
	_, addr, secret := startControlTestCore(t, `
proxy-providers:
  p: {type: inline, payload: [{type: direct, name: d1}, {type: direct, name: d2}]}
proxy-groups:
  - {name: LB, type: load-balance, strategy: round-robin, use: [p]}
  - {name: Outer, type: select, proxies: [LB, DIRECT]}`)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	view := probeJobRequest(t, addr, secret, "Outer", server.URL, 5000)
	if view.State != "done" {
		t.Fatalf("state %q", view.State)
	}
	names := map[string]bool{}
	for _, leaf := range view.Leaves {
		names[leaf.Ref.Name] = true
		if leaf.Outcome != "ok" || leaf.Delay < 1 {
			t.Fatalf("leaf %+v failed", leaf)
		}
	}
	if !names["d1"] || !names["d2"] || !names["DIRECT"] {
		t.Fatalf("unexpected leaves: %+v", view.Leaves)
	}
	if len(view.Groups) != 1 || view.Groups[0].Name != "LB" ||
		view.Groups[0].Delay == nil || *view.Groups[0].Delay < 1 {
		t.Fatalf("unexpected LB group result: %+v", view.Groups)
	}
}

func TestProbeJobValidation(t *testing.T) {
	_, addr, secret := startControlTestCore(t, "")
	post := func(body string) int {
		resp, _ := controlRequest(t, http.MethodPost, "http://"+addr+"/cx/v1/probes", secret, []byte(body))
		return resp.StatusCode
	}
	for _, tc := range []struct {
		body string
		want int
	}{
		{`{"group":"missing"}`, http.StatusNotFound},
		{`{"group":"DIRECT"}`, http.StatusBadRequest},
		{`{"group":"GLOBAL","timeout":-1}`, http.StatusBadRequest},
		{`{"group":"GLOBAL","expected":"bad"}`, http.StatusBadRequest},
		{`{"group":""}`, http.StatusBadRequest},
		{`{"group":"GLOBAL","extra":1}`, http.StatusBadRequest},
	} {
		if got := post(tc.body); got != tc.want {
			t.Errorf("%s: got %d want %d", tc.body, got, tc.want)
		}
	}
}

func TestProbeJobCancellation(t *testing.T) {
	_, addr, secret := startControlTestCore(t, `
proxy-groups:
  - {name: Manual, type: select, proxies: [DIRECT]}`)
	started := make(chan struct{}, 1)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case started <- struct{}{}:
		default:
		}
		<-r.Context().Done()
	}))
	defer server.Close()
	body := []byte(`{"group":"Manual","url":"` + server.URL + `","timeout":20000,"expected":"204"}`)
	resp, data := controlRequest(t, http.MethodPost, "http://"+addr+"/cx/v1/probes", secret, body)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("start: %s %s", resp.Status, data)
	}
	var view probeJobView
	if err := json.Unmarshal(data, &view); err != nil {
		t.Fatal(err)
	}
	select {
	case <-started:
	case <-time.After(3 * time.Second):
		t.Fatal("probe did not reach server")
	}
	resp, data = controlRequest(t, http.MethodDelete, "http://"+addr+"/cx/v1/probes/"+view.ID, secret, nil)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("cancel: %s %s", resp.Status, data)
	}
	final := waitProbeJob(t, addr, secret, view.ID)
	if final.State != "canceled" {
		t.Fatalf("canceled job state %q", final.State)
	}
}

func TestProbeJobAbortsWhenDownloadsInterrupted(t *testing.T) {
	_, addr, secret := startControlTestCore(t, `
proxy-groups:
  - {name: Manual, type: select, proxies: [DIRECT]}`)
	started := make(chan struct{}, 1)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case started <- struct{}{}:
		default:
		}
		<-r.Context().Done()
	}))
	defer server.Close()
	body := []byte(`{"group":"Manual","url":"` + server.URL + `","timeout":20000,"expected":"204"}`)
	resp, data := controlRequest(t, http.MethodPost, "http://"+addr+"/cx/v1/probes", secret, body)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("start: %s %s", resp.Status, data)
	}
	var view probeJobView
	if err := json.Unmarshal(data, &view); err != nil {
		t.Fatal(err)
	}
	select {
	case <-started:
	case <-time.After(3 * time.Second):
		t.Fatal("probe did not reach server")
	}
	if err := currentController.interruptDownloads(); err != nil {
		t.Fatal(err)
	}
	final := waitProbeJob(t, addr, secret, view.ID)
	if final.State != "canceled" {
		t.Fatalf("interrupted job state %q", final.State)
	}
}

func TestProbeJobRejectsWrongMethod(t *testing.T) {
	_, addr, secret := startControlTestCore(t, "")
	resp, _ := controlRequest(t, http.MethodGet, "http://"+addr+"/cx/v1/probes", secret, nil)
	if resp.StatusCode != http.StatusMethodNotAllowed {
		t.Fatalf("GET probes: %s", resp.Status)
	}
	resp, _ = controlRequest(t, http.MethodPost, "http://"+addr+"/cx/v1/probes/nope", secret, bytes.NewBufferString(`{}`).Bytes())
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("missing job: %s", resp.Status)
	}
}
