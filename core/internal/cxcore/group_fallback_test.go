package cxcore

import (
	"reflect"
	"strings"
	"testing"

	"github.com/metacubex/mihomo/config"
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
	raw, err := decodeRuntime(data)
	if err != nil {
		t.Fatal(err)
	}
	native, err := config.UnmarshalRawConfig(data)
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(raw.ProxyGroup, native.ProxyGroup) {
		t.Errorf("runtime changed proxy groups: %v", raw.ProxyGroup)
	}
	raw, err = decodeRuntime([]byte("proxy-groups: [null]"))
	if err != nil || len(raw.ProxyGroup) != 0 {
		t.Errorf("null group was not ignored: %v, %v", raw.ProxyGroup, err)
	}
	for _, group := range []string{"{empty-fallback: null, Empty-Fallback: DIRECT}", "{Empty-Fallback: REJECT, EMPTY-FALLBACK: DIRECT}"} {
		raw, err = decodeRuntime([]byte("proxy-groups: [" + group + "]"))
		if err != nil || len(raw.ProxyGroup) != 1 {
			t.Fatalf("ambiguous group was not normalized: %s: %v, %v", group, raw.ProxyGroup, err)
		}
		count := 0
		for key := range raw.ProxyGroup[0] {
			if strings.EqualFold(key, "empty-fallback") {
				count++
			}
		}
		if count != 1 {
			t.Errorf("duplicate fallback survived in %s: %v", group, raw.ProxyGroup[0])
		}
	}
}
