package policy

import "strings"

// NormalizeGroupFallback normalizes only the key. Leave the default to
// Mihomo so a provider can load through its own initially empty group.
func NormalizeGroupFallback(group map[string]any) bool {
	if group == nil {
		return false
	}
	const field = "empty-fallback"
	var key string
	for name := range group {
		if strings.EqualFold(name, field) {
			if key != "" {
				return false // Ambiguous spellings must not select a route by map order.
			}
			key = name
		}
	}
	if key != "" && key != field {
		group[field] = group[key]
		delete(group, key)
	}
	return true
}
