package policy

import "strings"

// ValidGroupFallback rejects ambiguous case variants without modifying the
// group. Mihomo resolves the key and supplies its own fallback when omitted.
func ValidGroupFallback(group map[string]any) bool {
	if group == nil {
		return false
	}
	seen := false
	for name := range group {
		if strings.EqualFold(name, "empty-fallback") {
			if seen {
				return false
			}
			seen = true
		}
	}
	return true
}
