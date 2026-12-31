package cxcore

import (
	"strings"
	"testing"
)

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
	cfg, err = decodeRuntime([]byte("proxy-groups: [null]"))
	if err != nil || len(cfg.ProxyGroups) != 0 {
		t.Errorf("null group was not ignored: %v, %v", cfg.ProxyGroups, err)
	}
	for _, group := range []string{"{empty-fallback: null, Empty-Fallback: DIRECT}", "{Empty-Fallback: REJECT, EMPTY-FALLBACK: DIRECT}"} {
		cfg, err = decodeRuntime([]byte("proxy-groups: [" + group + "]"))
		if err != nil || len(cfg.ProxyGroups) != 1 {
			t.Fatalf("ambiguous group was not normalized: %s: %v, %v", group, cfg.ProxyGroups, err)
		}
		count := 0
		for key := range cfg.ProxyGroups[0] {
			if strings.EqualFold(key, "empty-fallback") {
				count++
			}
		}
		if count != 1 {
			t.Errorf("duplicate fallback survived in %s: %v", group, cfg.ProxyGroups[0])
		}
	}
}
