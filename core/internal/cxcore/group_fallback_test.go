package cxcore

import "testing"

func TestRuntimeGroupFallback(t *testing.T) {
	raw, err := decodeRuntime([]byte(`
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
`))
	if err != nil {
		t.Fatal(err)
	}
	// Leave an invalid value intact for Mihomo to reject during parsing.
	want := []any{nil, nil, "", "  ", "DIRECT", "Node A", "COMPATIBLE", "REJECT", nil, false}
	if len(raw.ProxyGroup) != len(want) {
		t.Fatal(raw.ProxyGroup)
	}
	for i, group := range raw.ProxyGroup {
		value, present := group["empty-fallback"]
		wantField := group["name"] != "absent" && group["name"] != "different-key"
		if present != wantField || value != want[i] || group["Empty-Fallback"] != nil || group["EMPTY-FALLBACK"] != nil {
			t.Errorf("unexpected runtime group: %v", group)
		}
	}
	for _, group := range []string{"null", "{empty-fallback: null, Empty-Fallback: DIRECT}", "{Empty-Fallback: REJECT, EMPTY-FALLBACK: DIRECT}"} {
		if _, err := decodeRuntime([]byte("proxy-groups: [" + group + "]")); err == nil {
			t.Errorf("accepted ambiguous or invalid group: %s", group)
		}
	}
}
