package policy

import "strings"

type ProviderSource struct {
	Kind, Path, URL string
}

// ParseProviderSource matches Mihomo's case folding, but never lets two spellings compete for a field.
func ParseProviderSource(node map[string]any) (ProviderSource, bool) {
	var source ProviderSource
	var hasType, hasPath, hasURL, nullURL bool
	for key, value := range node {
		text, ok := value.(string)
		switch {
		case strings.EqualFold(key, "type"):
			if !ok || hasType {
				return ProviderSource{}, false
			}
			source.Kind, hasType = text, true
		case strings.EqualFold(key, "path"):
			if !ok || hasPath {
				return ProviderSource{}, false
			}
			source.Path, hasPath = text, true
		case strings.EqualFold(key, "url"):
			if hasURL || (!ok && value != nil) {
				return ProviderSource{}, false
			}
			source.URL, hasURL, nullURL = text, true, value == nil
		}
	}
	// Mihomo ignores a single null URL on non-HTTP sources. It still counts
	// as a field for duplicate detection, regardless of map iteration order.
	return source, !nullURL || source.Kind == "inline" || source.Kind == "file"
}

// Only explicit file and HTTP sources need host-specific approval. Inline
// payloads are checked in the document or by the engine on activation.
func (s Subscription) validSource(source ProviderSource) bool {
	switch source.Kind {
	case "file":
		return strings.TrimSpace(source.Path) != "" && s.AllowFile != nil && s.AllowFile(source.Path)
	case "http":
		return s.AllowURL != nil && s.AllowURL(source.URL)
	default:
		return false
	}
}

// ValidRuntimeProviders enforces restrictions on the generated runtime before
// any engine construction. Provider cache paths must have been stripped by now.
func (s Subscription) ValidRuntimeProviders(proxies, rules map[string]map[string]any) bool {
	for _, providers := range []map[string]map[string]any{proxies, rules} {
		for _, provider := range providers {
			source, ok := ParseProviderSource(provider)
			// The client strips HTTP cache paths before submission. Let Mihomo
			// validate the contents of inline payloads during construction.
			if !ok || (source.Kind == "http" && source.Path != "") ||
				(source.Kind != "inline" && !s.validSource(source)) {
				return false
			}
		}
	}
	return true
}
