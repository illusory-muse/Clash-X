package cxcore

import (
	"net/url"
	"strconv"
	"strings"
)

// Inactive subscriptions must be checked without constructing adapters or
// fetching remote providers. The full Mihomo parser runs only on activation.
func (s *WebProfiles) validSubscription(fields map[string]any) bool {
	usable := false
	for name, section := range fields {
		switch strings.ToLower(name) {
		case "code", "error", "errors", "status", "success", "message":
			return false
		}
		switch name {
		case "rules", "proxies", "proxy-groups":
			items, ok := section.([]any)
			if !ok {
				return false
			}
			for _, item := range items {
				if name == "rules" {
					if !validRule(asText(item)) {
						return false
					}
				} else if !namedEntry(item) {
					return false
				}
				usable = true
			}
		case "proxy-providers", "rule-providers":
			providers, ok := section.(map[string]any)
			if !ok {
				return false
			}
			for id, item := range providers {
				node, ok := item.(map[string]any)
				if !ok || strings.TrimSpace(id) == "" || !s.validProvider(node, name == "rule-providers") {
					return false
				}
				usable = true
			}
		}
	}
	return usable
}

func namedEntry(item any) bool {
	row, ok := item.(map[string]any)
	return ok && strings.TrimSpace(asText(row["name"])) != "" && strings.TrimSpace(asText(row["type"])) != ""
}

func validRule(rule string) bool {
	kind, rest, ok := strings.Cut(rule, ",")
	if !ok || strings.TrimSpace(kind) == "" {
		return false
	}
	arg, target, _ := strings.Cut(rest, ",")
	return strings.TrimSpace(arg) != "" && (strings.EqualFold(strings.TrimSpace(kind), "MATCH") || strings.TrimSpace(target) != "")
}

func (s *WebProfiles) validProvider(node map[string]any, rules bool) bool {
	switch asText(node["type"]) {
	case "inline":
		items, _ := node["payload"].([]any)
		for _, item := range items {
			if rules && strings.TrimSpace(asText(item)) == "" || !rules && !namedEntry(item) {
				return false
			}
		}
		return len(items) > 0
	case "file":
		name := asText(node["path"])
		return strings.TrimSpace(name) != "" && safeProviderPath(s.home, name)
	case "http":
		u, err := url.Parse(asText(node["url"]))
		if err != nil || (u.Scheme != "https" && u.Scheme != "http") || u.Hostname() == "" {
			return false
		}
		if u.Port() == "" {
			return true
		}
		port, err := strconv.ParseUint(u.Port(), 10, 16)
		return err == nil && port > 0
	default:
		return false
	}
}
