// Package policy defines runtime defaults and validates subscriptions without
// engine or platform dependencies. Source checks must not fetch providers.
package policy

import (
	"errors"
	"net/url"
	"strconv"
	"strings"
)

type Subscription struct {
	AllowURL  func(string) bool
	AllowFile func(string) bool
}

// ParseSubscriptionURL checks syntax only. Network and host policies are
// platform-specific: the Web server must not fetch private destinations.
func ParseSubscriptionURL(raw string) (*url.URL, error) {
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() == "" {
		return nil, errors.New("subscription URL is invalid")
	}
	if u.Scheme != "http" && u.Scheme != "https" {
		return nil, errors.New("subscription URL scheme is not HTTP or HTTPS")
	}
	if port := u.Port(); port != "" {
		n, err := strconv.ParseUint(port, 10, 16)
		if err != nil || n == 0 {
			return nil, errors.New("subscription URL port is invalid")
		}
	}
	return u, nil
}

// ValidDocument checks inactive subscriptions without constructing adapters or
// fetching remote providers. The full Mihomo parser runs only on activation.
func (s Subscription) ValidDocument(fields map[string]any) bool {
	usable := false
	for name, section := range fields {
		switch strings.ToLower(name) {
		case "code", "error", "errors", "status", "success", "message":
			return false
		}
		if section == nil {
			continue // empty YAML sections do not count as a usable subscription
		}
		switch name {
		case "rules", "proxies", "proxy-groups":
			items, ok := section.([]any)
			if !ok {
				return false
			}
			for _, item := range items {
				if name == "rules" {
					rule, _ := item.(string)
					if !validRule(rule) {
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
	return ok && nonblank(row["name"]) && nonblank(row["type"])
}

func validRule(rule string) bool {
	kind, rest, ok := strings.Cut(rule, ",")
	if !ok || strings.TrimSpace(kind) == "" {
		return false
	}
	arg, target, _ := strings.Cut(rest, ",")
	return strings.TrimSpace(arg) != "" && (strings.EqualFold(strings.TrimSpace(kind), "MATCH") || strings.TrimSpace(target) != "")
}

func (s Subscription) validProvider(node map[string]any, rules bool) bool {
	source, ok := ParseProviderSource(node)
	if !ok {
		return false
	}
	if source.Kind == "inline" {
		items, _ := node["payload"].([]any)
		for _, item := range items {
			if rules && !nonblank(item) || !rules && !namedEntry(item) {
				return false
			}
		}
		return len(items) > 0
	}
	return s.validSource(source)
}

func nonblank(v any) bool {
	text, _ := v.(string)
	return strings.TrimSpace(text) != ""
}
