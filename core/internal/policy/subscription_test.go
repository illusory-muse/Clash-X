package policy

import "testing"

func TestSubscriptionURLSyntaxIsSeparateFromDestinationPolicy(t *testing.T) {
	for _, raw := range []string{"https://example.org/sub", "http://127.0.0.1:8080/a", "http://[::1]:65535/list"} {
		if _, err := ParseSubscriptionURL(raw); err != nil {
			t.Errorf("%s: %v", raw, err)
		}
	}
	for _, raw := range []string{"file:///etc", "ftp://example.org", "http:///empty", "https://example.org:0", "http://host:65536", "http://host:abc"} {
		if _, err := ParseSubscriptionURL(raw); err == nil {
			t.Errorf("accepted invalid URL %q", raw)
		}
	}
}

func TestProviderFieldFoldingAndNulls(t *testing.T) {
	source, ok := ParseProviderSource(map[string]any{"TYPE": "file", "Path": "providers/example", "url": nil})
	if !ok || source != (ProviderSource{Kind: "file", Path: "providers/example"}) {
		t.Fatalf("unexpected source %+v", source)
	}
	for _, provider := range []map[string]any{
		{"Type": "inline", "type": "file"},
		{"Path": "a", "path": "b"},
		{"type": "file", "URL": nil, "url": "http://host"},
		{"type": "http", "url": nil},
		{"type": "http", "URL": 123},
		{"type": "inline", "path": nil},
	} {
		if _, ok := ParseProviderSource(provider); ok {
			t.Errorf("accepted ambiguous provider: %v", provider)
		}
	}
}

func TestSubscriptionDocumentRequiresUsableContent(t *testing.T) {
	s := Subscription{}
	provider := func(section string, payload ...any) map[string]any {
		return map[string]any{section: map[string]any{
			"p": map[string]any{"type": "inline", "payload": payload},
		}}
	}
	proxy := map[string]any{"type": "direct", "name": "test"}
	for _, doc := range []map[string]any{
		{"rules": []any{"MATCH,DIRECT"}, "proxies": nil},
		{"proxy-groups": []any{proxy}},
		provider("proxy-providers", proxy),
		provider("rule-providers", "example.org"),
	} {
		if !s.ValidDocument(doc) {
			t.Errorf("rejected valid document: %v", doc)
		}
	}
	for _, doc := range []map[string]any{
		{"rules": []any{"MATCH,DIRECT"}, "Error": nil},
		{"rules": []any{"DOMAIN,example.org"}},
		{"rules": []any{123}},
		{"proxies": []any{}},
		provider("proxy-providers", "bad entry"),
		provider("rule-providers", "  "),
		provider("rule-providers"),
	} {
		if s.ValidDocument(doc) {
			t.Errorf("accepted invalid document: %v", doc)
		}
	}
}

func TestRuntimeRejectsHTTPCachePathsAndChecksBothProviderGroups(t *testing.T) {
	const target = "https://example.org/rules"
	s := Subscription{
		AllowURL:  func(raw string) bool { return raw == target },
		AllowFile: func(name string) bool { return name == "local.yaml" },
	}
	remote := map[string]any{"type": "http", "url": target, "path": "cache.yaml"}
	doc := map[string]any{"rule-providers": map[string]any{"rules": remote}}
	if !s.ValidDocument(doc) || (Subscription{}).ValidDocument(doc) {
		t.Fatal("source should require host approval and allow the original cache path")
	}
	rules := map[string]map[string]any{"rules": remote}
	proxies := map[string]map[string]any{"proxies": {"type": "file", "path": "local.yaml"}}
	if s.ValidRuntimeProviders(proxies, rules) {
		t.Fatal("runtime accepted an HTTP provider cache path")
	}
	delete(remote, "path")
	if !s.ValidRuntimeProviders(proxies, rules) {
		t.Fatal("rejected runtime after stripping HTTP cache path")
	}
	proxies["proxies"]["path"] = "other.yaml"
	if s.ValidRuntimeProviders(proxies, rules) {
		t.Fatal("ignored denied proxy file path")
	}
}
