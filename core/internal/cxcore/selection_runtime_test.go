//go:build cx_runtime

package cxcore

import (
	"encoding/json"
	"net/http"
	"strings"
	"sync"
	"testing"

	controllerTest "github.com/metacubex/http/httptest"
	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/tunnel"
)

// A selector can be read while routing traffic or serializing a controller
// snapshot. Serializing HTTP writes alone would leave the data plane exposed.
func TestRuntimeConcurrentProxySelection(t *testing.T) {
	_, _, secret := startControlTestCore(t, `profile: {store-selected: false}
proxy-groups:
  - {name: Example, type: select, proxies: [DIRECT, REJECT]}`)
	handler := currentController.server.Handler
	group := tunnel.Proxies()["Example"].Adapter().(*outboundgroup.Selector)
	names := [2]string{"DIRECT", "REJECT"}
	var wg sync.WaitGroup
	for range 4 {
		wg.Go(func() {
			for range 80 {
				req := controllerTest.NewRequest(http.MethodGet, "/proxies", nil)
				req.Header.Set("Authorization", "Bearer "+secret)
				w := controllerTest.NewRecorder()
				handler.ServeHTTP(w, req)
				var view struct {
					Proxies map[string]struct{ Now string }
				}
				if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &view) != nil {
					t.Errorf("proxy list: %d", w.Code)
					return
				}
				if got := view.Proxies["Example"].Now; got != "DIRECT" && got != "REJECT" {
					t.Errorf("invalid selection %q", got)
					return
				}
			}
		})
	}
	for i := range 80 {
		body := `{"name":"` + names[i%2] + `"}`
		req := controllerTest.NewRequest(http.MethodPut, "/proxies/Example", strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+secret)
		w := controllerTest.NewRecorder()
		handler.ServeHTTP(w, req)
		if w.Code != 204 {
			t.Errorf("update: %d %s", w.Code, w.Body.String())
			break
		}
	}
	wg.Wait()
	if group.Now() != "REJECT" {
		t.Fatal("last selection lost")
	}

	// Reuse the static selector's provider so no health probes leave the test.
	option := outboundgroup.GroupCommonOption{Name: "automatic"}
	fallback, err := outboundgroup.NewFallback(option, outboundgroup.FallbackOption{}, group.EmptyFallback(), group.Providers())
	if err != nil {
		t.Fatal(err)
	}
	urlTest, err := outboundgroup.NewURLTest(option, outboundgroup.URLTestOption{}, group.EmptyFallback(), group.Providers())
	if err != nil {
		t.Fatal(err)
	}
	for _, auto := range []outboundgroup.ProxyGroup{fallback, urlTest} {
		selection := auto.(outboundgroup.SelectAble)
		for range 4 {
			wg.Go(func() {
				for range 80 {
					if _, err := auto.MarshalJSON(); err != nil {
						t.Error(err)
					}
					auto.Unwrap(nil, true)
				}
			})
		}
		for i := range 128 {
			selection.ForceSet("")
			if err := selection.Set(names[i%2]); err != nil {
				t.Error(err)
			}
		}
		wg.Wait()
		if got := auto.Now(); got != "REJECT" {
			t.Errorf("%s final choice: %s", auto.Type(), got)
		}
	}
}
