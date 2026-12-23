package policy

import "strings"

// NormalizeGroupFallback applies only to groups in the runtime copy of the
// profile. Mihomo's implicit COMPATIBLE would route directly whenever a
// provider fails or a filter leaves no nodes, including after a live update.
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
	value := group[field]
	if text, ok := value.(string); value == nil || ok && strings.TrimSpace(text) == "" {
		group[field] = "REJECT"
	}
	return true
}
