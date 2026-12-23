package cxcore

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	controllerTest "github.com/metacubex/http/httptest"
)

const manualGroupConfig = `profile: {store-selected: false}
proxy-groups:
  - {name: Example, type: select, proxies: [DIRECT, REJECT]}`

// Exercise both concurrent list requests made by the UI, other controller
// views and two clients selecting members in the same group.
func TestRuntimeConcurrentProxySelection(t *testing.T) {
	_, addr, secret := startControlTestCore(t, manualGroupConfig)
	handler := currentController.server.Handler
	var wg sync.WaitGroup
	for _, path := range []string{"/proxies", "/providers/proxies", "/group", "/proxies/Example", "/providers/proxies/default"} {
		wg.Go(func() {
			for range 32 {
				req := controllerTest.NewRequest(http.MethodGet, path, nil)
				req.Header.Set("Authorization", "Bearer "+secret)
				w := controllerTest.NewRecorder()
				handler.ServeHTTP(w, req)
				if w.Code != 200 || !json.Valid(w.Body.Bytes()) {
					t.Errorf("GET %s: %d %s", path, w.Code, w.Body.String())
					return
				}
				if path == "/proxies" {
					var view struct {
						Proxies map[string]struct{ Now string }
					}
					if err := json.Unmarshal(w.Body.Bytes(), &view); err != nil {
						t.Error(err)
						return
					}
					if got := view.Proxies["Example"].Now; got != "DIRECT" && got != "REJECT" {
						t.Errorf("invalid selection %q", got)
						return
					}
				}
			}
		})
	}
	for _, name := range []string{"DIRECT", "REJECT"} {
		wg.Go(func() {
			for range 48 {
				req := controllerTest.NewRequest(http.MethodPut, "/proxies/Example", strings.NewReader(`{"name":"`+name+`"}`))
				req.Header.Set("Authorization", "Bearer "+secret)
				w := controllerTest.NewRecorder()
				handler.ServeHTTP(w, req)
				if w.Code != 204 {
					t.Errorf("select %s: %d %s", name, w.Code, w.Body.String())
					return
				}
			}
		})
	}
	wg.Wait()
	url := "http://" + addr + "/proxies/Example"
	if resp, data := controlRequest(t, "PUT", url, secret, []byte(`{"name":"REJECT"}`)); resp.StatusCode != 204 {
		t.Fatalf("last selection: %s %s", resp.Status, data)
	}
	resp, data := controlRequest(t, "GET", url, secret, nil)
	var group struct{ Now string }
	if resp.StatusCode != 200 || json.Unmarshal(data, &group) != nil || group.Now != "REJECT" {
		t.Fatalf("last selection lost: %s %s", resp.Status, data)
	}
}

// Simulate backpressure at the first write, including a bodyless PUT reply.
type blockedGroupResponse struct {
	*controllerTest.ResponseRecorder
	block func()
}

func (w blockedGroupResponse) Write(data []byte) (int, error) {
	w.block()
	return w.ResponseRecorder.Write(data)
}

func (w blockedGroupResponse) WriteHeader(code int) {
	w.block()
	w.ResponseRecorder.WriteHeader(code)
}

func TestSlowGroupResponseDoesNotBlockSelectionOrStop(t *testing.T) {
	for _, tc := range []struct{ method, path, body string }{
		{"GET", "/providers/proxies", ""},
		{"PUT", "/proxies/Example", `{"name":"REJECT"}`},
	} {
		t.Run(tc.method, func(t *testing.T) {
			_, _, secret := startControlTestCore(t, manualGroupConfig)
			handler := currentController.server.Handler
			blocked, release := make(chan struct{}), make(chan struct{})
			w := blockedGroupResponse{controllerTest.NewRecorder(), sync.OnceFunc(func() {
				close(blocked)
				<-release
			})}
			req := controllerTest.NewRequest(tc.method, tc.path, strings.NewReader(tc.body))
			req.Header.Set("Authorization", "Bearer "+secret)
			done := make(chan struct{})
			go func() {
				defer close(done)
				handler.ServeHTTP(w, req)
			}()
			defer func() { close(release); <-done }()
			select {
			case <-blocked:
			case <-time.After(2 * time.Second):
				t.Fatal("response did not reach client")
			}
			stopped := make(chan int, 1)
			go func() {
				req := controllerTest.NewRequest("PUT", "/proxies/Example", strings.NewReader(`{"name":"DIRECT"}`))
				req.Header.Set("Authorization", "Bearer "+secret)
				next := controllerTest.NewRecorder()
				handler.ServeHTTP(next, req)
				StopAll()
				stopped <- next.Code
			}()
			select {
			case status := <-stopped:
				if status != 204 {
					t.Fatalf("selection: %d", status)
				}
			case <-time.After(2 * time.Second):
				t.Fatal("slow client blocked selection or stop")
			}
		})
	}
}

func TestSelectionDuringLeafProbe(t *testing.T) {
	_, addr, secret := startControlTestCore(t, manualGroupConfig)
	started, release := make(chan struct{}), make(chan struct{})
	resume := sync.OnceFunc(func() { close(release) })
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(started)
		<-release
		w.WriteHeader(http.StatusNoContent)
	}))
	defer target.Close()
	defer resume()
	handler := currentController.server.Handler
	finished := make(chan int, 1)
	go func() {
		req := controllerTest.NewRequest("GET", probeURL(addr, directDelay, target.URL, 5000), nil)
		req.Header.Set("Authorization", "Bearer "+secret)
		w := controllerTest.NewRecorder()
		handler.ServeHTTP(w, req)
		finished <- w.Code
	}()
	select {
	case <-started:
	case <-time.After(2 * time.Second):
		t.Fatal("probe failed to reach local server")
	}
	resp, data := controlRequest(t, "PUT", "http://"+addr+"/proxies/Example", secret, []byte(`{"name":"REJECT"}`))
	resume()
	if resp.StatusCode != 204 {
		t.Fatalf("selection failed during leaf probe: %s %s", resp.Status, data)
	}
	if code := <-finished; code != 200 {
		t.Fatalf("selection interrupted leaf probe: %d", code)
	}
}
