package cxcore

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
	"time"
)

const (
	delayProvider = "proxy-providers: {'office/home': {type: inline, payload: [{type: direct, name: 'node 1/2'}]}}"
	directDelay   = "/proxies/DIRECT/delay"
	providerDelay = "/providers/proxies/office%2Fhome/node%201%2F2/healthcheck"
)

func probeURL(addr, path, target string, timeout int) string {
	return fmt.Sprintf("http://%s%s?url=%s&timeout=%d&expected=204", addr, path, url.QueryEscape(target), timeout)
}

func TestDelayProbeContract(t *testing.T) {
	_, addr, secret := startControlTestCore(t, delayProvider)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	for _, path := range []string{directDelay, providerDelay} {
		u := probeURL(addr, path, server.URL, 5000)
		if resp, _ := controlRequest(t, "GET", u, "wrong", nil); resp.StatusCode != 401 {
			t.Fatalf("unauthorized %s: %s", path, resp.Status)
		}
		resp, data := controlRequest(t, "GET", u, secret, nil)
		var body struct{ Delay int }
		if resp.StatusCode != 200 || json.Unmarshal(data, &body) != nil || body.Delay < 1 {
			t.Fatalf("%s: %s %s", path, resp.Status, data)
		}
	}
	for _, tc := range []struct {
		path            string
		timeout, status int
	}{
		{"/proxies/not-found/delay", 1000, 404},
		{"/providers/proxies/missing/DIRECT/healthcheck", 1000, 404},
		{directDelay, 65536, 400},
		{directDelay, 0, 504},
	} {
		resp, _ := controlRequest(t, "GET", probeURL(addr, tc.path, server.URL, tc.timeout), secret, nil)
		if resp.StatusCode != tc.status {
			t.Errorf("%s timeout=%d: got %s, want %d", tc.path, tc.timeout, resp.Status, tc.status)
		}
	}
}

func TestDelayProbeCancellation(t *testing.T) {
	for _, action := range []string{"stop", "reload", "disconnect"} {
		t.Run(action, func(t *testing.T) {
			checkDelayCancellation(t, action)
		})
	}
}

func checkDelayCancellation(t *testing.T, action string) {
	t.Helper()
	port, addr, secret := startControlTestCore(t, delayProvider)
	started, canceled := make(chan struct{}), make(chan struct{})
	release := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(started)
		select {
		case <-r.Context().Done():
			close(canceled)
		case <-release:
		}
	}))
	defer server.Close()
	defer close(release)

	path := directDelay
	if action == "reload" {
		path = providerDelay
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, probeURL(addr, path, server.URL, 20000), nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Authorization", "Bearer "+secret)
	finished := make(chan int, 1)
	go func() {
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			finished <- 0
			return
		}
		_, _ = io.Copy(io.Discard, resp.Body)
		resp.Body.Close()
		finished <- resp.StatusCode
	}()
	select {
	case <-started:
	case code := <-finished:
		t.Fatalf("probe did not start: %d", code)
	case <-time.After(3 * time.Second):
		t.Fatal("probe failed to reach server")
	}

	switch action {
	case "stop":
		stopped := make(chan struct{})
		go func() { StopAll(); close(stopped) }()
		select {
		case <-stopped:
		case <-time.After(3 * time.Second):
			t.Fatal("StopAll blocked on delay")
		}
	case "reload":
		payload, _ := json.Marshal(map[string]string{"payload": fmt.Sprintf("mixed-port: %d\nmode: global", port)})
		resp, data := controlRequest(t, "PUT", "http://"+addr+"/configs", secret, payload)
		if resp.StatusCode != 204 {
			t.Fatalf("reload: %s %s", resp.Status, data)
		}
		dialMixed(t, port)
	case "disconnect":
		cancel()
	}
	select {
	case <-canceled:
	case <-time.After(3 * time.Second):
		t.Fatal("outbound request still active")
	}
	select {
	case code := <-finished:
		if action == "reload" && code != 504 {
			t.Fatalf("obsolete probe returned %d", code)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("probe did not finish")
	}
}

func TestDelayProbeCapacity(t *testing.T) {
	_, addr, secret := startControlTestCore(t, "")
	for range maxDelayProbes {
		_, done := currentController.probes.begin(context.Background(), time.Minute)
		if done == nil {
			t.Fatal("probe capacity exhausted early")
		}
		defer done()
	}
	resp, _ := controlRequest(t, "GET", probeURL(addr, directDelay, "http://127.0.0.1", 1000), secret, nil)
	if resp.StatusCode != 429 {
		t.Fatalf("overloaded probe returned %s", resp.Status)
	}
}
