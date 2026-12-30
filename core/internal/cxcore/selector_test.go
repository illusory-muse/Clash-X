package cxcore

import (
	"encoding/json"
	"sync"
	"testing"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/tunnel"
)

// The data path does not acquire the controller lock. Read through the same
// proxy that a nested rule or GLOBAL already references while the user selects.
func TestLiveSelectorRouting(t *testing.T) {
	_, addr, secret := startControlTestCore(t, `ipv6: true
profile: {store-selected: false}
proxy-groups:
  - {name: Inner, type: select, proxies: [DIRECT, REJECT], default-selected: REJECT, disable-udp: true}
  - {name: Outer, type: select, proxies: [Inner, DIRECT]}`)
	proxies := tunnel.Proxies()
	inner, outer := proxies["Inner"], proxies["Outer"]
	global := proxies["GLOBAL"].Adapter().(outboundgroup.SelectAble)
	if err := global.Set("Outer"); err != nil {
		t.Fatal(err)
	}
	if proxies["GLOBAL"].Unwrap(nil, false) != outer || outer.Unwrap(nil, false) != inner {
		t.Fatal("nested groups lost the original provider references")
	}
	if inner.SupportUDP() || inner.Unwrap(nil, false) != proxies["REJECT"] {
		t.Fatal("lost default selection or UDP policy")
	}
	choice := inner.Adapter().(outboundgroup.SelectAble)
	if err := choice.Set("missing"); err == nil || inner.Unwrap(nil, false) != proxies["REJECT"] {
		t.Fatal("invalid node changed the selection")
	}
	var wg sync.WaitGroup
	for range 3 {
		wg.Go(func() {
			for range 128 {
				p := outer.Unwrap(nil, false).Unwrap(nil, true)
				if p != proxies["DIRECT"] && p != proxies["REJECT"] {
					t.Error("observed a partial selection")
					return
				}
				if _, err := json.Marshal(inner); err != nil {
					t.Error(err)
					return
				}
			}
		})
	}
	for range 24 {
		choice.ForceSet("REJECT") // saved choice restored by ApplyConfig
		resp, body := controlRequest(t, "PUT", "http://"+addr+"/proxies/Inner", secret, []byte(`{"name":"DIRECT"}`))
		if resp.StatusCode != 204 {
			t.Errorf("select: %d %s", resp.StatusCode, body)
			break
		}
	}
	wg.Wait()
	if outer.Unwrap(nil, false).Unwrap(nil, false) != proxies["DIRECT"] {
		t.Fatal("new connection did not observe the last confirmed selection")
	}
}
