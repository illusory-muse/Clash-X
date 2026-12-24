package cxcore

import (
	"encoding/json"
	"testing"

	"go.yaml.in/yaml/v3"
)

func TestWebPatchDetachesAnchoredTun(t *testing.T) {
	// Exercise an actual false -> true change without creating a TUN device.
	var patch RuntimePatch
	if err := json.Unmarshal([]byte(`{"tun":{"enable":false}}`), &patch); err != nil {
		t.Fatal(err)
	}
	for _, source := range []string{
		"tun: &settings {enable: &flag false, mtu: 1400}\ncopy: *settings\nallow-lan: *flag\nipv6: *flag\n",
		"tun: {enable: &flag false, mtu: 1400}\ncopy: {enable: *flag}\nallow-lan: *flag\nipv6: *flag\n",
	} {
		for _, enabled := range []bool{true, false, true} {
			patch.Tun.Enable = &enabled
			updated, err := patchRuntimeYAML(source, patch)
			if err != nil {
				t.Fatal(err)
			}
			var doc map[string]any
			if err := yaml.Unmarshal([]byte(updated), &doc); err != nil {
				t.Fatal(err)
			}
			tun := doc["tun"].(map[string]any)
			if tun["enable"] != enabled || tun["mtu"] != 1400 || doc["copy"].(map[string]any)["enable"] != false ||
				doc["allow-lan"] != false || doc["ipv6"] != false {
				t.Fatalf("TUN edit changed shared settings: %s", updated)
			}
			source = updated
		}
	}
}
