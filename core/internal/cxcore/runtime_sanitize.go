package cxcore

import (
	"sort"
	"strings"
)

// sanitizeGroupFallbacks mirrors upstream: null groups are ignored and a
// group keeps exactly one empty-fallback key (the canonical spelling wins).
func sanitizeGroupFallbacks(groups []map[string]any) []map[string]any {
	out := make([]map[string]any, 0, len(groups))
	for _, group := range groups {
		if group == nil {
			continue
		}
		var keys []string
		for key := range group {
			if strings.EqualFold(key, "empty-fallback") {
				keys = append(keys, key)
			}
		}
		if len(keys) > 1 {
			sort.Strings(keys)
			keep := keys[0]
			for _, key := range keys {
				if key == "empty-fallback" {
					keep = key
				}
			}
			for _, key := range keys {
				if key != keep {
					delete(group, key)
				}
			}
		}
		out = append(out, group)
	}
	return out
}
