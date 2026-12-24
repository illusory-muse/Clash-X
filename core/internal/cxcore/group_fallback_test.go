package cxcore

import "testing"

func TestRuntimeGroupFallback(t *testing.T) {
	data := []byte(`
options: &options {Empty-Fallback: DIRECT}
proxy-groups:
  - {name: absent}
  - {name: null-value, empty-fallback: null}
  - {name: empty, empty-fallback: ''}
  - {name: whitespace, EMPTY-FALLBACK: '  '}
  - {name: inherited, <<: *options}
  - {name: custom, empty-fallback: 'Node A'}
  - {name: explicit, empty-fallback: COMPATIBLE}
  - {name: block, empty-fallback: REJECT}
  - {name: different-key, empty_fallback: DIRECT}
  - {name: invalid, empty-fallback: false}
`)
	cfg, err := decodeRuntime(data)
	if err != nil {
		t.Fatal(err)
	}
	if len(cfg.ProxyGroups) != 10 {
		t.Errorf("runtime changed proxy groups: %v", cfg.ProxyGroups)
	}
	for _, group := range []string{"null", "{empty-fallback: null, Empty-Fallback: DIRECT}", "{Empty-Fallback: REJECT, EMPTY-FALLBACK: DIRECT}"} {
		if _, err := decodeRuntime([]byte("proxy-groups: [" + group + "]")); err == nil {
			t.Errorf("accepted ambiguous or invalid group: %s", group)
		}
	}
}
